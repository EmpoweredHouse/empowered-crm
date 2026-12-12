defmodule CrmWeb.AccountsSettingsLive do
  @moduledoc """
  The signed-in member's mailboxes and calendars: connected at Google or Microsoft
  (`CrmWeb.OAuthController`), what others see of them and whose emails and meetings create
  people, how their imports stand (`Crm.Import.Sync`), a sync now, a disconnect; and the
  addresses and domains the member never imports from.
  """

  use CrmWeb, :live_view

  alias Crm.Accounts.{Providers, Tokens}
  alias Crm.Import.Sync
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Accounts")
     |> assign(:block_form, to_form(%{"handle" => ""}, as: :block))
     |> load()}
  end

  defp load(socket) do
    member = socket.assigns.actor.subject

    accounts =
      for account <-
            ContractCall.rows(socket, "crm.connected_accounts_of_member", %{owner_id: member}) do
        %{
          account: account,
          status: Sync.status(account.connected_account_id),
          authorized: Tokens.connected?(account.connected_account_id)
        }
      end

    socket
    |> assign(:accounts, accounts)
    |> assign(
      :blocklist,
      ContractCall.rows(socket, "crm.blocklist_of_member", %{owner_id: member})
    )
  end

  @impl true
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
      {:ok, :queued} -> {:noreply, put_flash(socket, :info, "The account is syncing")}
      {:error, _} -> {:noreply, put_flash(socket, :error, "The account could not be synced.")}
    end
  end

  def handle_event("block", %{"block" => %{"handle" => handle}}, socket),
    do: command(socket, "crm.block_handle", %{handle: String.trim(handle)}, "Blocked")

  def handle_event("unblock", %{"id" => id}, socket),
    do: command(socket, "crm.unblock_handle", %{blocklist_entry_id: id}, "Unblocked")

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, done) |> load()}
      {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  defp status_text(nil), do: "Not synced yet"

  defp status_text(%{failure: failure, failed_at: at}) when is_binary(failure),
    do: "Failed #{Records.at(at)} (#{String.replace(failure, "_", " ")})"

  defp status_text(%{synced_at: at}), do: "Synced #{Records.at(at)}"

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
        <h2 class="text-[15px] font-medium">
          {if @target == "new", do: "Connect a new account", else: "Confirm sharing before sign-in"}
        </h2>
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
    <Layouts.crm flash={@flash} navigation={@navigation} favorites={@favorites} flush>
      <div class="flex flex-1 flex-wrap items-stretch">
        <nav
          aria-label="Settings"
          class="flex w-full shrink-0 flex-col gap-0.5 border-b border-line-faint bg-surface-1 px-3 py-5 md:w-56 md:border-r md:border-b-0"
        >
          <.group_label class="px-2.5 pb-1">Your accounts</.group_label>
          <.link
            id="settings-accounts"
            navigate={~p"/settings/accounts"}
            aria-current="page"
            class="flex min-h-8 items-center rounded-md bg-surface-3 px-2.5 font-medium"
          >
            Mail and calendar
          </.link>
        </nav>

        <div class="flex min-w-0 flex-[999_1_560px] flex-col gap-5 px-4 py-7 md:px-8">
          <div class="flex flex-wrap items-end gap-3">
            <div class="flex min-w-64 flex-1 flex-col gap-1">
              <h1 class="text-[22px] font-medium">Mail and calendar</h1>
              <p class="text-fg-secondary">
                Your mailboxes and calendars, and what the CRM imports from them.
              </p>
            </div>
          </div>

          <.panel :if={@can_start and @providers != []} id="new-account">
            <.sharing_form id="connect" target="new" providers={@providers} />
          </.panel>

          <.empty :if={@accounts == []} id="accounts-empty">No account connected yet.</.empty>

          <.panel
            :for={%{account: account, status: status, authorized: authorized} <- @accounts}
            id={"account-#{account.connected_account_id}"}
          >
            <header class="flex flex-wrap items-center gap-3 border-b border-line-faint p-4">
              <.initial label={account.handle} shape={:round} />
              <div class="flex min-w-0 flex-1 basis-52 flex-col gap-1">
                <h2 class="truncate text-[15px] font-medium">{account.handle}</h2>
                <div class="flex flex-wrap gap-1.5">
                  <.chip>{Labels.label(:provider, account.provider)}</.chip>
                  <.chip>Mail: {status_text(status[:mail])}</.chip>
                  <.chip>Calendar: {status_text(status[:calendar])}</.chip>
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
                  phx-click="disconnect"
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

          <.panel id="blocklist" class="flex flex-col gap-3 p-4">
            <div class="flex flex-wrap items-center gap-3">
              <.group_label class="flex-1">
                Never imported from <span class="tabular-nums">{length(@blocklist)}</span>
              </.group_label>
              <.form
                :if={ContractCall.can?(@actor, "crm.block_handle")}
                for={@block_form}
                id="block-form"
                phx-submit="block"
                class="flex items-center gap-2 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
              >
                <.input
                  field={@block_form[:handle]}
                  placeholder="An address, or @domain"
                  aria-label="An address, or @domain"
                  class="input input-sm h-9 w-56"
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
                class="flex items-center gap-1 rounded-md border border-line-soft bg-surface-2 py-0.5 pr-0.5 pl-2"
              >
                <span class="eh-record text-fg-secondary">{entry.handle}</span>
                <button
                  :if={ContractCall.can?(@actor, "crm.unblock_handle")}
                  type="button"
                  phx-click="unblock"
                  phx-value-id={entry.blocklist_entry_id}
                  class="btn btn-ghost btn-xs btn-square"
                  aria-label="Unblock"
                >
                  <.icon name="hero-x-mark-micro" class="size-3" />
                </button>
              </li>
            </ul>
          </.panel>
        </div>
      </div>
    </Layouts.crm>
    """
  end
end
