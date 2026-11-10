defmodule Crm.Import.Contacts do
  @moduledoc """
  Twenty's contact auto-creation: the people and companies an import meets, created before the
  emails and meetings are recorded, so they are matched at once.

  - **Whose**: the account's policy. Email: the recipients of what the owner sent (`sent`), or
    everyone in what they sent and received (`sent_and_received`). Meetings: everyone in those the
    owner was invited to (`as_participant`), organized (`as_organizer`), or both.
  - **Work addresses only** (`Crm.Import.Filters.work?/1`), never the owner's nor a member's.
  - **A company per work domain**, found by its domain or added, named after it.
  - **A person matched is left as they are**; one in the trash is restored, and moved to their
    domain's company if they have none; anyone else is added, named from their display name or,
    without one, from their address, at their domain's company.

  Each command goes as `mail_sync` or `calendar_sync`. What it would do again it finds done, by
  looking first; its key, of the run and the address, only stops one run doing it twice. A key
  that outlived the run would be spent for good: a company trashed since an import added it, or
  a person restored once and deleted again, would never be added or restored again. A system actor's command is the application's own, which the
  engine asks no supplier for, so whether a domain or an email is taken is answered here with
  `Crm.Supplier`'s own functions, as for a member.
  """

  import Ecto.Query

  alias Crm.Contracts.Companies.Commands.AddCompany
  alias Crm.Contracts.People.Commands.{AddPerson, MovePersonToCompany, RestorePerson}
  alias Crm.Import.{Filters, Matching}
  alias Crm.Companies.DomainName
  alias Crm.Domain.Values.{Emails, FullName, Links}
  alias Crm.ReadModels
  alias EhOsContract.Actor

  require Logger

  @doc "Creates the contacts the account's emails call for."
  @spec from_emails(map(), [map()]) :: :ok
  def from_emails(account, messages) do
    own = own(account)

    addresses =
      case account.mail_contact_policy do
        :sent ->
          for m <- messages, m.from && m.from.handle == own, a <- m.to ++ m.cc ++ m.bcc, do: a

        :sent_and_received ->
          for m <- messages, a <- List.wrap(m.from) ++ m.to ++ m.cc ++ m.bcc, do: a

        _none ->
          []
      end

    create(addresses, :mail_sync)
  end

  @doc "Creates the contacts the account's meetings call for."
  @spec from_meetings(map(), [map()]) :: :ok
  def from_meetings(account, events) do
    own = own(account)

    addresses =
      for event <- events,
          not event.cancelled,
          wanted?(account.calendar_contact_policy, organizer?(event, own)),
          address <- List.wrap(event.organizer) ++ event.attendees,
          do: address

    create(addresses, :calendar_sync)
  end

  defp organizer?(%{organizer: %{handle: handle}}, own), do: handle == own
  defp organizer?(_event, _own), do: false

  defp wanted?(:as_participant_and_organizer, _organizer?), do: true
  defp wanted?(:as_participant, organizer?), do: not organizer?
  defp wanted?(:as_organizer, organizer?), do: organizer?
  defp wanted?(_none, _organizer?), do: false

  defp create([], _actor), do: :ok

  defp create(addresses, actor) do
    members = members()
    run = Ecto.UUID.generate()

    addresses
    |> Enum.uniq_by(& &1.handle)
    |> Enum.reject(&(&1.handle in members or not Filters.work?(&1.handle)))
    |> then(fn candidates ->
      matched = Matching.people(Enum.map(candidates, & &1.handle))
      Enum.reject(candidates, &Map.has_key?(matched, &1.handle))
    end)
    |> Enum.each(&contact(run, &1, Actor.system(actor)))
  end

  # The handles of every connected account: members, never contacts.
  defp members do
    from(a in "connected_accounts", select: a.connected_account_id)
    |> ReadModels.repo().all()
    |> Enum.map(&ReadModels.get(Crm.Accounts.ConnectedAccountsTable.table(), &1))
    |> Enum.map(&String.downcase((&1 && &1.handle) || ""))
  end

  # Whether the person or the company is there already is asked under the engine's append lock,
  # in the transaction that adds them, as the engine asks the supplier for a member's command: two
  # imports meeting the same address at once add it once.
  defp contact(run, address, actor) do
    repo = ReadModels.repo()

    {:ok, :ok} =
      repo.transaction(fn ->
        :ok = EhOsContract.Store.lock(repo)
        contact_locked(run, address, actor)
        :ok
      end)

    :ok
  end

  defp contact_locked(run, address, actor) do
    key = "contact:#{run}:#{digest(address.handle)}"

    case deleted_person(address.handle) do
      %{person_id: id, company_id: company} ->
        dispatch(Crm.Contracts.People, %RestorePerson{person_id: id}, actor, key <> ":restore")

        if company == nil do
          with {:ok, company} <- company(address.handle, actor, run) do
            dispatch(
              Crm.Contracts.People,
              %MovePersonToCompany{person_id: id, company_id: company},
              actor,
              key <> ":move"
            )
          end
        end

      nil ->
        with {:ok, company} <- company(address.handle, actor, run) do
          dispatch(
            Crm.Contracts.People,
            %AddPerson{
              name: name(address),
              emails: %Emails{primary_email: address.handle},
              company_id: company,
              email_in_use: Crm.Supplier.email_in_use?(address.handle, nil)
            },
            actor,
            key <> ":add"
          )
        end
    end
  end

  defp deleted_person(handle) do
    from(p in "people",
      where: p.deleted and p.primary_email == ^handle,
      order_by: p.person_id,
      limit: 1,
      select: %{person_id: p.person_id, company_id: p.company_id}
    )
    |> ReadModels.repo().one()
  end

  defp company(handle, actor, run) do
    domain = Filters.domain(handle)

    case ReadModels.repo().one(
           from(c in "companies",
             where: not c.deleted and c.domain == ^DomainName.normalize(domain),
             limit: 1,
             select: c.company_id
           )
         ) do
      nil ->
        case dispatch(
               Crm.Contracts.Companies,
               %AddCompany{
                 name: company_name(domain),
                 domain_name: %Links{primary_link_url: "https://" <> domain},
                 domain_in_use: Crm.Supplier.domain_in_use?(DomainName.normalize(domain), nil)
               },
               actor,
               "company:#{run}:#{digest(domain)}"
             ) do
          {:ok, receipt} -> {:ok, receipt.identity[:company_id] || existing(domain)}
          :error -> {:ok, nil}
        end

      id ->
        {:ok, id}
    end
  end

  defp existing(domain),
    do:
      ReadModels.repo().one(
        from(c in "companies",
          where: not c.deleted and c.domain == ^domain,
          limit: 1,
          select: c.company_id
        )
      )

  defp dispatch(contract, command, actor, key) do
    case EhOsContract.dispatch(contract, command, actor: actor, idempotency_key: key) do
      {:ok, receipt} ->
        {:ok, receipt}

      {:error, reason} ->
        # A rule refusing (the email was someone's meanwhile) leaves the contact as it was.
        Logger.info("an import's contact was not created: #{rule(reason)}")
        :error
    end
  end

  # A handle in a key, hashed: the engine takes keys of 255 bytes at most.
  defp digest(text), do: Base.url_encode64(:crypto.hash(:sha256, text), padding: false)

  defp rule(%EhOsContract.Rejection{invariant: rule}), do: Atom.to_string(rule)
  defp rule(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp rule(_reason), do: "refused"

  @doc "A person's name from their display name, or else from their address."
  @spec name(%{handle: String.t(), display_name: String.t() | nil}) :: map()
  def name(%{display_name: name}) when is_binary(name) and name != "" do
    if String.contains?(name, "@"), do: from_handle(name), else: split(name)
  end

  def name(%{handle: handle}), do: from_handle(handle)

  defp from_handle(handle) do
    handle
    |> String.split("@")
    |> hd()
    |> String.split(~r/[._\-+]/, trim: true)
    |> Enum.map(&String.capitalize/1)
    |> Enum.join(" ")
    |> split()
  end

  defp split(name) do
    case String.split(String.trim(name), ~r/\s+/, parts: 2) do
      [first, last] -> %FullName{first_name: first, last_name: last}
      [first] -> %FullName{first_name: first, last_name: nil}
    end
  end

  @doc "A company's name from its domain: `airbnb.com` is Airbnb."
  @spec company_name(String.t()) :: String.t()
  def company_name(domain), do: domain |> String.split(".") |> hd() |> String.capitalize()

  defp own(account), do: String.downcase(account.handle || "")
end
