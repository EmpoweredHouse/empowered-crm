defmodule CrmWeb.AccountsSettingsLive do
  @moduledoc """
  The signed-in member's mailboxes and calendars: connected at Google or Microsoft
  (`CrmWeb.OAuthController`), what others see of them and whose emails and meetings create
  people, how their imports stand (`Crm.Import.Sync`), a sync now, a disconnect; and the
  addresses and domains the member never imports from.
  """

  use CrmWeb, :live_view

  alias Crm.Accounts.Providers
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
        %{account: account, status: Sync.status(account.connected_account_id)}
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
    if Enum.any?(socket.assigns.accounts, &(&1.account.connected_account_id == id)) do
      Crm.Import.Job.enqueue(id, "mail")
      Crm.Import.Job.enqueue(id, "calendar")
    end

    {:noreply, put_flash(socket, :info, "The account is syncing")}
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

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :providers,
        for(p <- Providers.providers(), do: {p, Providers.configured?(p)})
      )

    ~H"""
    <Layouts.crm flash={@flash} current={:settings} favorites={@favorites}>
      <:title icon="hero-adjustments-horizontal">Settings · Accounts</:title>
      <p class="eh-body text-fg-secondary">
        Your mailboxes and calendars, and what the CRM imports from them.
      </p>

      <div :if={ContractCall.can?(@actor, "crm.connect_account")} id="connect" class="flex gap-2">
        <.button
          :for={{provider, configured} <- @providers}
          :if={configured}
          id={"connect-#{provider}"}
          href={~p"/settings/accounts/connect/#{provider}"}
          variant="primary"
        >
          Connect {Labels.label(:provider, provider)}
        </.button>
      </div>

      <.empty :if={@accounts == []} id="accounts-empty">No account connected yet.</.empty>

      <article
        :for={%{account: account, status: status} <- @accounts}
        id={"account-#{account.connected_account_id}"}
        class="space-y-4 rounded border border-line-faint bg-surface-1 p-4"
      >
        <header class="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 class="eh-h3">{account.handle}</h2>
            <p class="eh-caption text-fg-tertiary">
              {Labels.label(:provider, account.provider)} · Mail: {status_text(status[:mail])} ·
              Calendar: {status_text(status[:calendar])}
            </p>
          </div>
          <div class="flex gap-2">
            <.button
              id={"sync-#{account.connected_account_id}"}
              phx-click="sync"
              phx-value-id={account.connected_account_id}
            >
              Sync now
            </.button>
            <.button
              :if={ContractCall.can?(@actor, "crm.disconnect_account")}
              id={"disconnect-#{account.connected_account_id}"}
              phx-click="disconnect"
              phx-value-id={account.connected_account_id}
              data-confirm="Disconnect this account? What it imported stays."
            >
              Disconnect
            </.button>
          </div>
        </header>

        <div class="grid gap-4 md:grid-cols-2">
          <.form
            :if={ContractCall.can?(@actor, "crm.configure_mail")}
            for={%{}}
            id={"mail-#{account.connected_account_id}"}
            phx-submit="mail"
            class="space-y-2"
          >
            <input type="hidden" name="account" value={account.connected_account_id} />
            <h3 class="eh-body">Email</h3>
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
            <.button id={"mail-save-#{account.connected_account_id}"}>Save</.button>
          </.form>

          <.form
            :if={ContractCall.can?(@actor, "crm.configure_calendar")}
            for={%{}}
            id={"calendar-#{account.connected_account_id}"}
            phx-submit="calendar"
            class="space-y-2"
          >
            <input type="hidden" name="account" value={account.connected_account_id} />
            <h3 class="eh-body">Calendar</h3>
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
            <.button id={"calendar-save-#{account.connected_account_id}"}>Save</.button>
          </.form>
        </div>
      </article>

      <section id="blocklist" class="space-y-3">
        <h2 class="eh-h3">Never imported from</h2>
        <.form
          :if={ContractCall.can?(@actor, "crm.block_handle")}
          for={@block_form}
          id="block-form"
          phx-submit="block"
          class="flex items-end gap-2"
        >
          <.input
            field={@block_form[:handle]}
            label="An address, or @domain"
            placeholder="@spam.example"
          />
          <.button id="block-submit">Block</.button>
        </.form>
        <.empty :if={@blocklist == []} id="blocklist-empty">Nothing blocked.</.empty>
        <ul id="blocked" class="flex flex-wrap gap-2">
          <li
            :for={entry <- @blocklist}
            id={"blocked-#{entry.blocklist_entry_id}"}
            class="flex items-center gap-1 rounded border border-line-faint px-2 py-1"
          >
            <span class="eh-record">{entry.handle}</span>
            <button
              :if={ContractCall.can?(@actor, "crm.unblock_handle")}
              type="button"
              phx-click="unblock"
              phx-value-id={entry.blocklist_entry_id}
              class="btn btn-ghost btn-xs"
              aria-label="Unblock"
            >
              <.icon name="hero-x-mark-micro" class="size-3" />
            </button>
          </li>
        </ul>
      </section>
    </Layouts.crm>
    """
  end
end
