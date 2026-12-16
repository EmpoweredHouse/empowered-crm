defmodule CrmWeb.AccountsSettingsLive do
  @moduledoc """
  The signed-in member's mailboxes and calendars: connected at Google or Microsoft
  (`CrmWeb.OAuthController`), what others see of them and whose emails and meetings create
  people, how their imports stand (`Crm.Import.Sync`), a sync now, a disconnect; and the
  addresses and domains the member never imports from.
  """

  use CrmWeb, :live_view

  alias Crm.Accounts.Providers
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{AccountSettings, Labels, Records}

  @sections %{
    "industries" => "Industries",
    "reporting" => "Reporting currency",
    "metrics" => "Business metrics",
    "fields" => "Custom fields"
  }

  @impl true
  def mount(%{"section" => section}, _, socket) when is_map_key(@sections, section) do
    if connected?(socket), do: Process.send_after(self(), :field_access, 15_000)

    {:ok,
     assign(socket,
       page_title: @sections[section],
       section: section,
       origin: origin(get_connect_params(socket))
     )}
  end

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Settings", section: nil)
     |> assign(:origin, origin(get_connect_params(socket)))
     |> assign(:block_form, to_form(%{"handle" => ""}, as: :block))
     |> load()}
  end

  @impl true
  def handle_info(:field_access, socket) do
    if ContractCall.actor(socket) == {:ok, socket.assigns.actor} do
      Process.send_after(self(), :field_access, 15_000)
      {:noreply, socket}
    else
      {:noreply, redirect(socket, to: ~p"/settings/accounts?section=#{socket.assigns.section}")}
    end
  end

  # Only a permitted list can supply a return path. Never navigate to a client URL.
  defp origin(%{"_live_referer" => url}) when is_binary(url), do: URI.parse(url)
  defp origin(_), do: %URI{}

  defp destination(links, origin) do
    lists = Enum.reject(links, &(&1.key == :settings))

    case Enum.find(lists, &(&1.path == origin.path)) do
      nil ->
        List.first(lists)

      %{key: key} = link when key in [:companies, :people] ->
        %{link | path: link.path <> directory_suffix(origin.query)}

      link ->
        %{link | path: link.path <> filters(origin.query)}
    end
  end

  defp directory_suffix(query) do
    case CrmWeb.Directory.parse(query) do
      {:ok, params} when map_size(params) == 0 -> ""
      {:ok, params} -> "?" <> URI.encode_query(params)
      :invalid -> "?view=invalid"
    end
  end

  defp filters(query) do
    case URI.decode_query(query || "")
         |> Map.take(~w(q sort dir trash preview company status mine stage))
         |> URI.encode_query() do
      "" -> ""
      params -> "?" <> params
    end
  end

  defp load(socket) do
    case AccountSettings.read(socket) do
      {:ok, settings} ->
        navigation = CrmWeb.Navigation.for_view(settings.actor, __MODULE__)
        socket |> assign(settings) |> assign(:navigation, navigation)

      {:error, reason} when reason in [:expired, :signed_out] ->
        redirect(socket, to: "/auth/ehos/sign-in")

      {:error, _} ->
        assign(socket,
          accounts: unavailable(socket.assigns[:accounts]),
          blocklist: unavailable(socket.assigns[:blocklist])
        )
    end
  end

  defp unavailable(:denied), do: :denied
  defp unavailable(_), do: :unavailable

  @impl true
  def handle_event(_, _, %{assigns: %{section: section}} = socket) when not is_nil(section),
    do: {:noreply, socket}

  def handle_event("retry_settings", _, socket), do: {:noreply, load(socket)}

  def handle_event("mail", %{"account" => id} = params, socket) do
    command(
      socket,
      "crm.configure_mail",
      %{
        connected_account_id: id,
        visibility: Labels.parse(:mail_visibility, params["visibility"]),
        contact_policy: Labels.parse(:mail_contact_policy, params["contact_policy"]),
        exclude_non_professional_emails: params["exclude_non_professional_emails"] == "true",
        exclude_group_emails: params["exclude_group_emails"] == "true"
      },
      "Mail settings saved"
    )
  end

  def handle_event("calendar", %{"account" => id} = params, socket) do
    command(
      socket,
      "crm.configure_calendar",
      %{
        connected_account_id: id,
        visibility: Labels.parse(:calendar_visibility, params["visibility"]),
        contact_policy: Labels.parse(:calendar_contact_policy, params["contact_policy"]),
        exclude_private_events: params["exclude_private_events"] == "true"
      },
      "Calendar settings saved"
    )
  end

  def handle_event("disconnect", %{"id" => id}, socket),
    do:
      command(
        socket,
        "crm.disconnect_account",
        %{connected_account_id: id},
        "Account disconnected"
      )

  def handle_event("sync", %{"id" => id}, socket) do
    case CrmWeb.AccountConnection.sync(socket, id) do
      {:ok, :queued} ->
        {:noreply,
         feedback(
           socket,
           :info,
           "Sync requested. Recent requests may be combined. Reload for results."
         )}

      {:error, _} ->
        {:noreply, socket |> feedback(:error, "Couldn’t queue sync. Try again.") |> load()}
    end
  end

  def handle_event("block", %{"block" => %{"handle" => handle}}, socket),
    do: command(socket, "crm.block_handle", %{handle: String.trim(handle)}, "Blocked")

  def handle_event("unblock", %{"id" => id}, socket),
    do: command(socket, "crm.unblock_handle", %{blocklist_entry_id: id}, "Unblocked")

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, receipt} ->
        {:noreply, socket |> reset_block(name, receipt) |> feedback(:info, done) |> load()}

      {:error, message} ->
        {:noreply, socket |> feedback(:error, message) |> load()}
    end
  end

  defp feedback(socket, kind, message), do: socket |> clear_flash() |> put_flash(kind, message)

  # LiveView preserves the value of a focused input. Replace just this field
  # after an accepted block and leave it alone on refusals and other actions.
  defp reset_block(socket, "crm.block_handle", receipt) do
    id = "block-#{receipt.identity.blocklist_entry_id}"
    assign(socket, :block_form, to_form(%{"handle" => ""}, as: :block, id: id))
  end

  defp reset_block(socket, _, _), do: socket

  defp status_text(nil), do: "Not synced yet"

  defp status_text(%{failure: failure, failed_at: at}) when is_binary(failure),
    do: "Failed #{sync_time(at)} (#{String.replace(failure, "_", " ")})"

  defp status_text(%{synced_at: at}), do: "Synced #{sync_time(at)}"

  # The schemaless import status query returns UTC timestamps as naive datetimes.
  defp sync_time(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> Records.at()
  defp sync_time(at), do: Records.at(at)

  defp sharing_form(assigns) do
    ~H"""
    <.form
      for={%{}}
      id={@id}
      action={~p"/settings/accounts/connect"}
      method="post"
      class="flex flex-col gap-3 p-4"
    >
      <input type="hidden" name="target" value={@target} />
      <div class="space-y-1">
        <h3 class="text-[15px] font-medium">
          {if @target == "new", do: "Connect a new account", else: "Confirm sharing before sign-in"}
        </h3>
        <p class="text-fg-secondary">
          Choose what colleagues can see, including older emails and meetings imported again.
          Metadata shows who and when.
        </p>
        <p :if={@target != "new"} class="text-fg-secondary">
          Your choices replace the sharing settings for this account, including its existing history.
        </p>
      </div>
      <div class="grid gap-x-4 md:grid-cols-2">
        <.input
          :for={
            {channel, label, visibility} <- [
              {"mail", "Email", :mail_visibility},
              {"calendar", "Calendar", :calendar_visibility}
            ]
          }
          id={"#{@id}-#{channel}"}
          type="select"
          name={channel}
          label={label}
          prompt="Choose what to share"
          value=""
          options={Labels.options(visibility)}
          required
        />
      </div>
      <div class="flex flex-wrap gap-2">
        <.button
          :for={provider <- @providers}
          id={"#{@id}-#{provider}"}
          name="provider"
          value={provider}
          type="submit"
          variant="primary"
        >
          {if @target == "new", do: "Connect", else: "Sign in with"} {Labels.label(
            :provider,
            provider
          )}
        </.button>
      </div>
    </.form>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        return_to: destination(assigns.navigation.links, assigns.origin),
        workspace: workspace_sections(assigns.actor),
        accounts_link: visible_section?(assigns, :accounts, "crm.connected_accounts_of_member"),
        blocklist_link: visible_section?(assigns, :blocklist, "crm.blocklist_of_member")
      )

    ~H"""
    <div class="contents max-md:[&_.toast]:top-auto max-md:[&_.toast]:bottom-16 max-md:[&_.toast]:z-40 [&_.toast>.alert]:max-w-full">
      <Layouts.crm
        flash={@flash}
        palette={@palette}
        navigation={@navigation}
        favorites={@favorites}
        flush
      >
        <div class="flex min-w-0 flex-1 flex-col lg:flex-row">
          <nav
            aria-label="Settings"
            class="shrink-0 border-b border-line-faint bg-surface-1 px-3 py-3 lg:w-[220px] lg:border-r lg:border-b-0 lg:py-5"
          >
            <.link
              :if={@return_to}
              id="settings-return"
              navigate={@return_to.path}
              class="inline-flex min-h-9 items-center gap-2 text-fg-secondary hover:text-fg"
            >
              <.icon name="hero-arrow-left" class="size-4" /> Back to {@return_to.label}
            </.link>
            <.link
              :if={!@return_to}
              id="settings-return"
              href={~p"/"}
              class="inline-flex min-h-9 items-center gap-2"
            >
              <.icon name="hero-arrow-left" class="size-4" /> Back to home
            </.link>
            <div :if={@accounts_link or @blocklist_link} id="settings-personal" class="mt-3">
              <.group_label class="px-2.5">You</.group_label>
              <div class="mt-1 flex flex-wrap gap-0.5 lg:flex-col">
                <.setting_link
                  :if={@accounts_link}
                  id="settings-accounts"
                  href={
                    if @section,
                      do: "/settings/accounts#connected-accounts",
                      else: "#connected-accounts"
                  }
                  icon="hero-envelope"
                >Mail and calendar</.setting_link>
                <.setting_link
                  :if={@blocklist_link}
                  id="settings-blocklist"
                  href={if @section, do: "/settings/accounts#blocklist", else: "#blocklist"}
                  icon="hero-no-symbol"
                >Blocklist</.setting_link>
                <.setting_link id="settings-access" href={~p"/access"} icon="hero-key">
                  Your access
                </.setting_link>
              </div>
            </div>
            <div :for={{group, links} <- @workspace} class="mt-3">
              <.group_label class="px-2.5">{group}</.group_label>
              <div class="mt-1 flex flex-wrap gap-0.5 lg:flex-col">
                <.link
                  :for={{key, label} <- links}
                  href={~p"/settings/accounts?section=#{key}"}
                  aria-current={@section == key && "page"}
                  class="flex min-h-8 items-center rounded-md border border-transparent px-2.5 text-fg-secondary hover:bg-surface-2 aria-[current=page]:border-line-soft aria-[current=page]:bg-surface-3 aria-[current=page]:font-medium aria-[current=page]:text-fg"
                >{label}</.link>
              </div>
            </div>
          </nav>

          <div class="min-w-0 flex-1 px-4 py-5 md:px-8 md:py-7">
            <.live_component
              :if={@section == "industries"}
              module={CrmWeb.IndustriesPanel}
              id="industries-panel"
              session={@session}
            />
            <.live_component
              :if={@section == "reporting"}
              module={CrmWeb.ReportingPanel}
              id="reporting-panel"
              session={@session}
            />
            <.live_component
              :if={@section == "metrics"}
              module={CrmWeb.MetricsPanel}
              id="metric-panel"
              session={@session}
            />
            <.live_component
              :if={@section == "fields"}
              module={CrmWeb.CustomFieldsPanel}
              id="field-panel"
              session={@session}
            />
            <div :if={is_nil(@section)} class="flex min-w-0 flex-col gap-8">
              <h1 class="sr-only">Settings</h1>
              <p
                :if={@accounts == :denied and @blocklist == :denied}
                id="settings-denied"
                role="status"
              >
                Your roles do not include account or blocklist access.
              </p>
              <section
                :if={@accounts != :denied}
                id="connected-accounts"
                tabindex="-1"
                aria-labelledby="accounts-title"
                class="flex flex-col gap-4"
              >
                <div>
                  <h2 id="accounts-title" class="text-[22px] font-medium">Mail and calendar</h2>
                  <p class="text-fg-secondary">Manage sync and choose what colleagues can see.</p>
                </div>
                <.retry
                  :if={@accounts == :unavailable}
                  id="retry-accounts"
                  label="accounts"
                  target="#connected-accounts"
                />
                <.accounts :if={is_list(@accounts)} actor={@actor} accounts={@accounts} />
              </section>
              <section
                :if={@blocklist != :denied}
                id="blocklist"
                tabindex="-1"
                aria-labelledby="blocklist-title"
                class="flex flex-col gap-4"
              >
                <div>
                  <h2 id="blocklist-title" class="text-[22px] font-medium">Blocklist</h2>
                  <p class="text-fg-secondary">Skip imports from these addresses and domains.</p>
                </div>
                <.retry
                  :if={@blocklist == :unavailable}
                  id="retry-blocklist"
                  label="the blocklist"
                  target="#blocklist"
                />
                <.blocklist
                  :if={is_list(@blocklist)}
                  actor={@actor}
                  blocklist={@blocklist}
                  block_form={@block_form}
                />
              </section>
            </div>
          </div>
        </div>
      </Layouts.crm>
    </div>
    """
  end

  # Personal settings have already read both sections and can distinguish denial from an outage.
  defp visible_section?(%{section: nil} = assigns, key, _capability),
    do: Map.fetch!(assigns, key) != :denied

  defp visible_section?(assigns, _key, capability),
    do: ContractCall.can?(assigns.actor, capability)

  defp workspace_sections(actor) do
    groups = [
      {"Workspace",
       [{"reporting", Crm.Authorizer.direct?(actor, "crm.find_reporting_currency")}]},
      {"Data model",
       [
         {"industries", Crm.Authorizer.direct?(actor, "crm.get_industry_tree")},
         {"fields", CrmWeb.Live.FieldSettings.admin?(actor)},
         {"metrics", Crm.Metrics.admin?(actor)}
       ]}
    ]

    for {group, items} <- groups,
        links = for({key, true} <- items, do: {key, @sections[key]}),
        links != [],
        do: {group, links}
  end

  defp setting_link(assigns) do
    ~H"""
    <.link
      id={@id}
      href={@href}
      class="flex min-h-8 items-center gap-2 rounded-md px-2.5 text-fg-secondary hover:bg-surface-3 hover:text-fg"
    >
      <.icon name={@icon} class="size-4 text-fg-secondary" /> {render_slot(@inner_block)}
    </.link>
    """
  end

  defp retry(assigns) do
    ~H"""
    <.panel class="flex flex-wrap items-center justify-between gap-3 p-4">
      <p role="alert">Couldn’t load {@label}.</p>
      <.button
        id={@id}
        type="button"
        phx-click={JS.focus(to: @target) |> JS.push("retry_settings")}
        aria-label={"Try again to load #{@label}"}
        phx-disable-with="Loading…"
      >Try again</.button>
    </.panel>
    """
  end

  defp accounts(assigns) do
    can_connect =
      ContractCall.can?(assigns.actor, "crm.connect_account") and
        ContractCall.can?(assigns.actor, "crm.connected_accounts_of_member")

    can_configure =
      ContractCall.can?(assigns.actor, "crm.configure_mail") and
        ContractCall.can?(assigns.actor, "crm.configure_calendar")

    providers = Enum.filter(Providers.providers(), &Providers.configured?/1)

    assigns =
      assign(assigns,
        providers: providers,
        can_connect: can_connect,
        can_start: can_connect and can_configure
      )

    ~H"""
    <.empty :if={@accounts == []} id="accounts-empty">No account connected yet.</.empty>

    <.panel
      :for={%{account: account, status: status, authorized: authorized} <- @accounts}
      id={"account-#{account.connected_account_id}"}
    >
      <header class="flex flex-wrap items-center gap-3 border-b border-line-faint p-4">
        <.initial label={account.handle} shape={:round} />
        <div class="flex min-w-0 flex-1 basis-52 flex-col gap-1">
          <h3 class="truncate text-[15px] font-medium">{account.handle}</h3>
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
            <.chip>{Labels.label(:provider, account.provider)}</.chip>
            <span class="text-xs text-fg-secondary [overflow-wrap:anywhere]">Last mail sync: {status_text(
              status[:mail]
            )}</span>
            <span class="text-xs text-fg-secondary [overflow-wrap:anywhere]">Last calendar sync: {status_text(
              status[:calendar]
            )}</span>
          </div>
        </div>
        <div class="flex flex-wrap gap-2">
          <.form
            :if={authorized and @can_connect and account.provider in @providers}
            id={"reauthorize-#{account.connected_account_id}"}
            for={%{}}
            action={~p"/settings/accounts/connect"}
            method="post"
          >
            <input type="hidden" name="provider" value={account.provider} />
            <.button name="reauthorize" value={account.connected_account_id} type="submit">
              Sign in again
            </.button>
          </.form>
          <.button
            :if={authorized}
            id={"sync-#{account.connected_account_id}"}
            phx-click="sync"
            phx-value-id={account.connected_account_id}
          >
            <.icon name="hero-arrow-path" /> Sync now
          </.button>
          <.button
            :if={ContractCall.can?(@actor, "crm.disconnect_account")}
            id={"disconnect-#{account.connected_account_id}"}
            phx-click={JS.focus(to: "#connected-accounts") |> JS.push("disconnect")}
            phx-value-id={account.connected_account_id}
            data-confirm="Disconnect this account? What it imported stays."
            class="btn btn-ghost"
          >
            Disconnect
          </.button>
        </div>
      </header>

      <.sharing_form
        :if={not authorized and @can_start and account.provider in @providers}
        id={"authorize-#{account.connected_account_id}"}
        target={account.connected_account_id}
        providers={[account.provider]}
      />

      <div class="grid md:grid-cols-2">
        <.form
          :if={ContractCall.can?(@actor, "crm.configure_mail")}
          for={%{}}
          id={"mail-#{account.connected_account_id}"}
          phx-submit="mail"
          class="flex flex-col p-4 md:border-r md:border-line-faint"
        >
          <input type="hidden" name="account" value={account.connected_account_id} />
          <.group_label class="mb-1">Email</.group_label>
          <.input
            type="select"
            name="visibility"
            label="Others see"
            value={Atom.to_string(account.mail_visibility)}
            options={Labels.options(:mail_visibility)}
          />
          <.input
            type="select"
            name="contact_policy"
            label="People are created from"
            value={Atom.to_string(account.mail_contact_policy)}
            options={Labels.options(:mail_contact_policy)}
          />
          <.input
            type="checkbox"
            name="exclude_non_professional_emails"
            label="Leave out personal addresses"
            value={account.exclude_non_professional_emails}
          />
          <.input
            type="checkbox"
            name="exclude_group_emails"
            label="Leave out group addresses"
            value={account.exclude_group_emails}
          />
          <div>
            <.button id={"mail-save-#{account.connected_account_id}"}>Save</.button>
          </div>
        </.form>

        <.form
          :if={ContractCall.can?(@actor, "crm.configure_calendar")}
          for={%{}}
          id={"calendar-#{account.connected_account_id}"}
          phx-submit="calendar"
          class="flex flex-col border-t border-line-faint p-4 md:border-t-0"
        >
          <input type="hidden" name="account" value={account.connected_account_id} />
          <.group_label class="mb-1">Calendar</.group_label>
          <.input
            type="select"
            name="visibility"
            label="Others see"
            value={Atom.to_string(account.calendar_visibility)}
            options={Labels.options(:calendar_visibility)}
          />
          <.input
            type="select"
            name="contact_policy"
            label="People are created from"
            value={Atom.to_string(account.calendar_contact_policy)}
            options={Labels.options(:calendar_contact_policy)}
          />
          <.input
            type="checkbox"
            name="exclude_private_events"
            label="Leave out private meetings"
            value={account.exclude_private_events}
          />
          <div>
            <.button id={"calendar-save-#{account.connected_account_id}"}>Save</.button>
          </div>
        </.form>
      </div>
    </.panel>

    <.panel :if={@can_start and @providers != []} id="new-account">
      <.sharing_form id="connect" target="new" providers={@providers} />
    </.panel>
    """
  end

  defp blocklist(assigns) do
    ~H"""
    <.panel class="flex flex-col gap-3 p-4">
      <div class="flex flex-wrap items-center gap-3">
        <.group_label class="flex-1">
          Blocked addresses and domains <span class="tabular-nums">({length(@blocklist)})</span>
        </.group_label>
        <.form
          :if={ContractCall.can?(@actor, "crm.block_handle")}
          for={@block_form}
          id="block-form"
          phx-submit="block"
          class="flex min-w-0 max-w-full flex-wrap items-center gap-2 [&_.fieldset]:min-w-0 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
        >
          <.input
            field={@block_form[:handle]}
            phx-mounted={@block_form.id != "block" && JS.focus()}
            placeholder="An address, or @domain"
            aria-label="An address, or @domain"
            class="input input-sm h-10 w-56 max-w-full"
          />
          <.button id="block-submit" class="btn btn-sm h-9">Block</.button>
        </.form>
      </div>
      <p :if={@blocklist == []} id="blocklist-empty" class="text-fg-tertiary">
        Nothing blocked.
      </p>
      <ul id="blocked" class="flex flex-wrap gap-1.5">
        <li
          :for={entry <- @blocklist}
          id={"blocked-#{entry.blocklist_entry_id}"}
          class="flex max-w-full items-center gap-1 rounded-md border border-line-soft bg-surface-2 py-0.5 pr-0.5 pl-2"
        >
          <span class="eh-record min-w-0 break-all text-fg-secondary">{entry.handle}</span>
          <button
            :if={ContractCall.can?(@actor, "crm.unblock_handle")}
            type="button"
            phx-click={JS.focus(to: "#blocklist") |> JS.push("unblock")}
            phx-value-id={entry.blocklist_entry_id}
            class="btn btn-ghost btn-sm btn-square shrink-0"
            aria-label={"Unblock #{entry.handle}"}
          >
            <.icon name="hero-x-mark-micro" class="size-3" />
          </button>
        </li>
      </ul>
    </.panel>
    """
  end
end
