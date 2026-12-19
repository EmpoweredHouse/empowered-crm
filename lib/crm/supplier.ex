defmodule Crm.Supplier do
  @moduledoc """
  What a decision depends on that the caller does not get to say (`supplied_by: :host` in the
  contracts): whether a domain or an email is already another record's, who the member is that
  connects an account or blocks a handle, what a stored file is, what a campaign's draft says,
  and which version of a workflow is active. It answers from the read models, which dispatch
  writes in the transaction of the command that changes them.
  """

  @behaviour EhosContract.Supplier

  import Ecto.Query

  alias Crm.Attachments.FileStore
  alias Crm.Companies.DomainName
  alias Crm.ReadModels

  @value_commands for kind <- ~w(company person opportunity),
                      op <- ~w(set clear),
                      do: String.to_atom("#{op}_#{kind}_custom_value")
  @qualifications Crm.Companies.Qualifications.commands()
  @impl true
  def supply(actor, %{name: name, given: c})
      when name in [:save_opportunity_view, :revise_opportunity_view] do
    :ok = EhosContract.Store.lock(ReadModels.repo())
    facts = %{definition_available: Crm.OpportunityViews.available?(actor, c)}

    {:ok,
     if(name == :save_opportunity_view,
       do: Map.put(facts, :author_id, actor.subject),
       else: facts
     )}
  end

  def supply(_, %{name: name, given: c}) when name in @qualifications do
    :ok = EhosContract.Store.lock(ReadModels.repo())
    {:ok, Crm.Companies.Qualifications.facts(name, c)}
  end

  def supply(actor, %{name: name, given: c})
      when name in [:confirm_booking, :correct_booking, :withdraw_booking],
      do: {:ok, Crm.Bookings.facts(actor, name, c)}

  def supply(_, %{name: :add_industry}), do: {:ok, %{industry_id: Ecto.UUID.generate()}}

  def supply(actor, %{name: name, given: c}) when name in @value_commands do
    {kind, op} = Crm.CustomValues.action("crm.#{name}")
    {:ok, Crm.CustomValues.Store.facts(actor, kind, op, c)}
  end

  def supply(_, %{name: :define_metric, given: c}),
    do: {:ok, %{key_available: Crm.Metrics.available?(c.definition)}}

  def supply(_, %{name: :set_metric_enabled, given: %{enabled: false}}),
    do: {:ok, %{reference: :unverifiable}}

  def supply(actor, %{name: action, given: c})
      when action in [:save_metric_formula, :activate_metric_formula],
      do: Crm.Metrics.Review.facts(actor, "crm.#{action}", c)

  def supply(actor, %{name: :set_metric_enabled, given: c}),
    do: {:ok, %{reference: Crm.Metrics.Review.reenable(actor, c.metric_id)}}

  def supply(_, %{name: :activate_manual_metric, given: c}),
    do: {:ok, %{reference: Crm.Metrics.reference(c.metric_id)}}

  def supply(_, %{name: name, given: c})
      when name in [:define_custom_field, :revise_custom_field],
      do: {:ok, Crm.CustomFields.reservations(c)}

  def supply(_, %{name: :archive_custom_field, given: c}),
    do: {:ok, %{dependencies_clear: Crm.CustomFields.Dependencies.status(c.field_id) == :clear}}

  def supply(%{subject: author} = actor, %{name: :publish_workspace_view, given: given}) do
    :ok = EhosContract.Store.lock(Crm.ReadModels.repo())

    {:ok,
     %{
       author_id: author,
       definition_available:
         Crm.WorkspaceViews.Definition.available?(actor, given.kind, given.definition)
     }}
  end

  def supply(actor, %{name: :revise_workspace_view, given: given}) do
    :ok = EhosContract.Store.lock(Crm.ReadModels.repo())
    kind = Crm.WorkspaceViews.kind(given.workspace_view_id)

    {:ok,
     %{
       definition_available:
         Crm.WorkspaceViews.Definition.available?(actor, kind, given.definition)
     }}
  end

  def supply(%{kind: :credential}, %{name: name})
      when name in [
             :destroy_person,
             :destroy_company,
             :destroy_opportunity,
             :destroy_task,
             :destroy_note,
             :destroy_dashboard,
             :destroy_attachment
           ] do
    {:ok, %{expected_deletion_id: nil}}
  end

  def supply(%{subject: member}, %{name: action, given: %{person_id: id}})
      when action in [:claim_person_ownership, :release_person_ownership] do
    :ok = EhosContract.Store.lock(ReadModels.repo())
    row = Crm.People.PersonOwnership.find(id)

    case action do
      :claim_person_ownership ->
        {:ok, %{owner_id: member, person_unowned: match?(%{owner_id: nil}, row)}}

      :release_person_ownership ->
        {:ok, %{owner_id: member, owns_person: match?(%{owner_id: ^member}, row)}}
    end
  end

  def supply(_actor, %{name: name, given: given})
      when name in [
             :set_account_brief,
             :set_account_rating,
             :clear_account_rating,
             :set_account_tags
           ] do
    :ok = EhosContract.Store.lock(ReadModels.repo())
    {:ok, %{revision_current: Crm.Companies.AccountContexts.current?(name, given)}}
  end

  def supply(_actor, %{name: name, given: given})
      when name in [:select_main_contact, :clear_main_contact] do
    :ok = EhosContract.Store.lock(ReadModels.repo())
    {:ok, Crm.Companies.MainContacts.facts(given)}
  end

  def supply(_actor, %{name: name, given: given}) when name in [:add_company, :edit_company] do
    {:ok,
     %{domain_in_use: domain_in_use?(DomainName.of(given[:domain_name]), given[:company_id])}}
  end

  def supply(_actor, %{name: name, given: given}) when name in [:add_person, :edit_person] do
    email = Crm.People.PeopleTable.primary_email(given[:emails])
    {:ok, %{email_in_use: email_in_use?(email, given[:person_id])}}
  end

  # A workflow runs its active version; a version is activated again only when it was the last
  # one active, and activating one names the version it puts aside.
  def supply(_actor, %{name: :trigger_workflow, given: given}) do
    workflow = ReadModels.get(Crm.Workflows.Tables.workflows(), given[:workflow_id])
    {:ok, %{version_id: workflow && workflow.active_version_id}}
  end

  def supply(_actor, %{name: :activate_workflow, given: given}) do
    with %{workflow_id: id} <- ReadModels.get(Crm.Workflows.Tables.versions(), given[:version_id]),
         %{} = workflow <- ReadModels.get(Crm.Workflows.Tables.workflows(), id) do
      {:ok,
       %{
         last_active: workflow.last_active_version_id == given[:version_id],
         previous_version_id: workflow.active_version_id
       }}
    else
      _none -> {:ok, %{last_active: false, previous_version_id: nil}}
    end
  end

  # A campaign is scheduled as its draft stands, not as the caller says it does.
  def supply(_actor, %{name: :schedule_campaign, given: given}) do
    case ReadModels.get(Crm.Campaigns.Tables.campaigns(), given[:campaign_id]) do
      nil ->
        {:ok, %{subject: nil, text: nil, list_id: nil}}

      campaign ->
        text = campaign.body && Map.get(campaign.body, :markdown)
        {:ok, %{subject: campaign.subject, text: text, list_id: campaign.list_id}}
    end
  end

  # What the command says of the file it claims is the stored file's, never the caller's.
  def supply(_actor, %{name: :attach_file, given: given}) do
    case FileStore.info(given[:file_id]) do
      nil ->
        {:ok, %{size: 0, sha256: nil, file_stored: false}}

      %{size: size, sha256: sha256} ->
        {:ok, %{size: size, sha256: sha256, file_stored: not FileStore.claimed?(given.file_id)}}
    end
  end

  def supply(%{subject: member}, %{name: :connect_account}), do: {:ok, %{owner_id: member}}

  def supply(%{subject: member}, %{name: :block_handle, given: given}) do
    handle = String.downcase(given.handle)

    blocked =
      from(r in "blocklist", where: r.owner_id == ^member and r.handle == ^handle)
      |> ReadModels.repo().exists?()

    {:ok, %{owner_id: member, already_blocked: blocked}}
  end

  @doc "Whether an active person other than `person_id` has `email` as primary email."
  @spec email_in_use?(String.t() | nil, String.t() | nil) :: boolean()
  def email_in_use?(nil, _person_id), do: false

  def email_in_use?(email, person_id) do
    from(r in "people", where: r.primary_email == ^email and not r.deleted)
    |> other_than(:person_id, person_id)
    |> ReadModels.repo().exists?()
  end

  @doc "Whether an active company other than `company_id` has the domain `domain`."
  @spec domain_in_use?(String.t() | nil, String.t() | nil) :: boolean()
  def domain_in_use?(nil, _company_id), do: false

  def domain_in_use?(domain, company_id) do
    from(r in "companies", where: r.domain == ^domain and not r.deleted)
    |> other_than(:company_id, company_id)
    |> ReadModels.repo().exists?()
  end

  defp other_than(query, _key, nil), do: query
  defp other_than(query, key, id), do: where(query, [r], field(r, ^key) != ^id)
end
