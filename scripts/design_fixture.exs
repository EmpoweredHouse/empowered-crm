unless Mix.env() in [:dev, :test],
  do: Mix.raise("The design fixture is for local development only.")

defmodule Crm.DesignFixture do
  @moduledoc "A local handoff between two signed-in members, with one private exchange."

  alias Crm.Import.{Ids, Recorder}
  alias CrmWeb.ContractCall
  alias EhosContract.Auth.{Development, Session}

  @owner "design-owner"
  @colleague "design-colleague"
  @mailbox %{handle: "owner@studio.example", display_name: "Design Owner"}
  @customer %{handle: "buyer@alder.example", display_name: "Alder Purchasing"}
  @thread "residency-review"

  # A stopped run may have committed any prefix. An extra event, even an edit or
  # a record on another account, changes what a reviewer can see.
  @history [
    {"crm.companies.added", "actor:" <> @owner},
    {"crm.opportunities.created", "actor:" <> @owner},
    {"crm.opportunities.created", "actor:" <> @colleague},
    {"crm.tasks.created", "actor:" <> @owner},
    {"crm.tasks.linked", "actor:" <> @owner},
    {"crm.accounts.connected", "actor:" <> @owner},
    {"crm.accounts.mail_settings_changed", "actor:" <> @owner},
    {"crm.messages.email_imported", "system:mail_sync"},
    {"crm.messages.email_imported", "system:mail_sync"},
    {"crm.messages.linked", "actor:" <> @owner}
  ]

  @spec local!() :: :ok
  def local! do
    ids = run(sign_in(@owner), sign_in(@colleague))

    IO.puts(:stderr, """
    Company     /companies/#{ids.company}
    Proposal    /opportunities/#{ids.proposal}
    Renewal     /opportunities/#{ids.renewal}
    Follow-up   /tasks/#{ids.task}
    """)
  end

  defp sign_in(subject) do
    case Development.sign_in(subject, ["crm.member"]) do
      {:ok, token} -> %{Session.session_key() => token}
      {:error, _} -> Mix.raise("Local member sign-in failed. Check development mode.")
    end
  end

  defp member(session, subject) do
    case ContractCall.actor(session) do
      {:ok, %{subject: ^subject} = actor} -> actor
      _ -> Mix.raise("Expected the fixture member's session. Restart with resume.")
    end
  end

  defp verify!(phase) do
    events = EhosContract.Store.read_all(Crm.Repo, 0, length(@history) + 1)
    history = Enum.map(events, &{&1.type, &1.actor})
    expected = if phase == :before, do: Enum.take(@history, length(events)), else: @history

    unless history == expected and Crm.Favorites.list(@owner) == [] and
             Crm.Favorites.list(@colleague) == [] do
      Mix.raise("Unexpected data in the design database. Use new for a clean comparison.")
    end
  end

  @spec run(ContractCall.as(), ContractCall.as()) :: map()
  def run(owner_session, colleague_session) do
    owner = member(owner_session, @owner)
    colleague = member(colleague_session, @colleague)
    verify!(:before)

    company =
      command(owner, "add_company", %{name: "Alder Studio", account_owner_id: @owner}).company_id

    proposal =
      command(owner, "create_opportunity", %{
        name: "Hosting proposal",
        company_id: company,
        stage: :proposal,
        owner_id: @owner
      }).opportunity_id

    renewal =
      command(colleague, "create_opportunity", %{
        name: "Support renewal",
        company_id: company,
        stage: :meeting,
        owner_id: @colleague
      }).opportunity_id

    task =
      command(owner, "create_task", %{
        title: "Confirm residency sign-off",
        due_at: ~U[2027-01-15 09:00:00Z],
        assignee_id: @colleague
      }).task_id

    command(owner, "link_task", %{task_id: task, opportunity_id: proposal})
    account = mailbox(owner)

    unless Recorder.emails(account, exchange(), []) == {:ok, 2},
      do: Mix.raise("Could not record the design exchange")

    thread = Ids.of("thread", account.connected_account_id, @thread)
    command(owner, "link_thread", %{message_thread_id: thread, opportunity_id: proposal})
    verify!(:after)

    %{
      company: company,
      proposal: proposal,
      renewal: renewal,
      task: task,
      account: account.connected_account_id,
      thread: thread
    }
  end

  # Each member submits each command once, including one opportunity per member.
  defp command(actor, name, input) do
    key = "design-fixture:v1:#{actor.subject}:#{name}"

    case ContractCall.command(actor, "crm." <> name, input, key) do
      {:ok, receipt} -> receipt.identity
      {:error, message} -> Mix.raise("Design fixture failed at #{name}. #{message}")
    end
  end

  defp mailbox(owner) do
    id =
      command(owner, "connect_account", %{provider: :google, handle: @mailbox.handle}).connected_account_id

    command(owner, "configure_mail", %{
      connected_account_id: id,
      visibility: :metadata,
      contact_policy: :none,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    # A replay returns the original receipt even if sharing has changed since.
    accounts = ContractCall.rows(owner, "crm.connected_accounts_of_member", %{owner_id: @owner})

    case Enum.find(accounts, &(&1.connected_account_id == id)) do
      %{mail_visibility: :metadata, handle: handle} = account when handle == @mailbox.handle ->
        account

      _ ->
        Mix.raise("The fixture mailbox is missing or its sharing has changed")
    end
  end

  defp exchange do
    [
      message(
        "question",
        @customer,
        @mailbox,
        ~U[2027-01-12 10:00:00Z],
        "Where will our data stay?"
      ),
      message(
        "reply",
        @mailbox,
        @customer,
        ~U[2027-01-12 11:00:00Z],
        "In the EU. Can you confirm approval by Friday?"
      )
    ]
  end

  defp message(id, from, to, at, text) do
    %{
      provider_id: id,
      thread_id: @thread,
      header_message_id: "<#{id}@alder.example>",
      subject: "Hosting region review",
      text: text,
      received_at: at,
      from: from,
      to: [to],
      cc: [],
      bcc: [],
      list: false
    }
  end
end

defmodule Crm.DesignServer do
  @moduledoc "Runs migrations, the fixture and Phoenix on one checkout-local comparison database."

  alias EhosContract.Auth.Development

  @port 4155
  @url "http://localhost:#{@port}"

  @spec start!([String.t()]) :: no_return()
  def start!(args) do
    if Mix.env() != :dev or Process.whereis(Crm.Supervisor) != nil,
      do: Mix.raise("Use mix run --no-start scripts/design_fixture.exs new or resume")

    unless Development.refusal() == :ok,
      do: Mix.raise("Local development sign-in is unavailable.")

    check_port!()
    marker = Path.join(Mix.Project.build_path(), "design_fixture_db")

    config =
      Application.fetch_env!(:crm, Crm.Repo)
      |> Keyword.take([:username, :password, :pool_size])
      |> Keyword.merge(hostname: "localhost", port: 5432, log: false)

    Application.put_env(:crm, Crm.Repo, database!(args, marker, config))
    Application.put_env(:crm, Oban, repo: Crm.Repo, queues: false, plugins: false)
    Application.put_env(:crm, CrmWeb.Health, server: false)
    Application.put_env(:crm, Development, url: @url)
    endpoint = Application.fetch_env!(:crm, CrmWeb.Endpoint)

    Application.put_env(
      :crm,
      CrmWeb.Endpoint,
      Keyword.merge(endpoint,
        server: true,
        watchers: [],
        http: [ip: {127, 0, 0, 1}, port: @port],
        url: [host: "localhost", port: @port]
      )
    )

    Mix.Task.run("ecto.migrate", ["--quiet"])

    case Application.ensure_all_started(:crm) do
      {:ok, _} ->
        :ok

      {:error, _} ->
        Mix.raise("Development boot failed. Check port #{@port} and retry with resume.")
    end

    verify_sign_in!()
    Crm.DesignFixture.local!()

    IO.puts(
      :stderr,
      "Ready at #{@url}. Use the private development sign-in file for this server."
    )

    Process.sleep(:infinity)
  end

  # A second launch must not replace the running comparison's database selection.
  defp check_port! do
    case :gen_tcp.listen(@port, ip: {127, 0, 0, 1}, reuseaddr: true) do
      {:ok, socket} -> :gen_tcp.close(socket)
      {:error, _} -> Mix.raise("Port #{@port} is unavailable. Stop the comparison server first.")
    end
  end

  defp verify_sign_in! do
    with {:ok, @url <> "/dev/sign-in?token=" <> token} <- File.read(Development.address_file()),
         true <- Development.token?(String.trim(token)) do
      :ok
    else
      _ -> Mix.raise("Sign-in file unavailable. Stop other servers in this checkout and resume.")
    end
  end

  defp database!(["new"], marker, config) do
    name = ("crm_design_" <> Ecto.UUID.generate()) |> String.replace("-", "")
    repo = Keyword.put(config, :database, name)
    # Never adopt an existing database or use the ordinary development database.
    case Ecto.Adapters.Postgres.storage_up(repo) do
      :ok ->
        File.write!(marker, name)
        repo

      {:error, _} ->
        Mix.raise("Could not create an isolated database. Check local PostgreSQL and retry new.")
    end
  end

  defp database!(["resume"], marker, config) do
    with {:ok, name} <- File.read(marker),
         true <- Regex.match?(~r/\Acrm_design_[0-9a-f]{32}\z/, name),
         repo = Keyword.put(config, :database, name),
         :up <- Ecto.Adapters.Postgres.storage_status(repo) do
      repo
    else
      _ -> Mix.raise("No usable comparison database. Check local PostgreSQL or start with new.")
    end
  end

  defp database!(_, _, _), do: Mix.raise("Specify new or resume for the design fixture.")
end

if Mix.env() == :dev, do: Crm.DesignServer.start!(System.argv())
