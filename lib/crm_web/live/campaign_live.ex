defmodule CrmWeb.CampaignLive do
  @moduledoc """
  A campaign: its draft (name, subject, list, text in markdown), changed while it is one;
  scheduled to send at a time, taken back, or cancelled; and, once it sends, its counters and
  deliveries, which the sender and the recipients' links keep (`Crm.Campaigns.Sender`).
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:campaign_id, id) |> load()

    case socket.assigns.campaign do
      nil ->
        {:ok,
         socket |> put_flash(:error, "No such campaign") |> push_navigate(to: ~p"/campaigns")}

      campaign ->
        people = ContractCall.rows(socket, "crm.list_people")

        {:ok,
         socket
         |> assign(:page_title, campaign.name)
         |> assign(:people, Map.new(people, &{&1.person_id, Records.person_name(&1)}))
         |> assign(
           :list_options,
           for(l <- ContractCall.rows(socket, "crm.list_lists"), do: {l.name, l.list_id})
         )}
    end
  end

  defp load(socket) do
    id = socket.assigns.campaign_id
    campaign = ContractCall.row(socket, "crm.find_campaign", %{campaign_id: id})

    socket
    |> assign(:campaign, campaign)
    |> assign(
      :deliveries,
      ContractCall.rows(socket, "crm.deliveries_of_campaign", %{campaign_id: id})
    )
    |> assign(:form, campaign && draft_form(campaign))
  end

  defp draft_form(c),
    do:
      to_form(
        %{
          "name" => c.name,
          "subject" => c.subject,
          "list_id" => c.list_id || "",
          "body" => c.body && Map.get(c.body, :markdown),
          "send_at" => ""
        },
        as: :campaign
      )

  @impl true
  def handle_event("save", %{"campaign" => p}, socket) do
    command(
      socket,
      "crm.edit_campaign",
      %{
        campaign_id: socket.assigns.campaign_id,
        name: Records.blank(p["name"]) || "Untitled campaign",
        subject: Records.blank(p["subject"]),
        list_id: Records.blank(p["list_id"]),
        body: if(text = Records.blank(p["body"]), do: %{markdown: text})
      },
      "Draft saved"
    )
  end

  def handle_event("schedule", %{"send_at" => send_at}, socket) do
    case NaiveDateTime.from_iso8601(send_at <> ":00") do
      {:ok, naive} ->
        command(
          socket,
          "crm.schedule_campaign",
          %{
            campaign_id: socket.assigns.campaign_id,
            send_at: DateTime.from_naive!(naive, "Etc/UTC")
          },
          "Campaign scheduled"
        )

      _bad ->
        {:noreply, put_flash(socket, :error, "Choose when it sends.")}
    end
  end

  def handle_event(action, _params, socket) when action in ~w(unschedule cancel),
    do:
      command(
        socket,
        "crm.#{action}_campaign",
        %{campaign_id: socket.assigns.campaign_id},
        "Done"
      )

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, done) |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} current={:campaigns} favorites={@favorites}>
      <.record_title eyebrow="Campaign" title={@campaign.name}>
        <:actions>
          <span id="campaign-status" class="badge">{Labels.label(:campaign_status, @campaign.status)}</span>
          <.button
            :if={
              @campaign.status == :scheduled && ContractCall.can?(@actor, "crm.unschedule_campaign")
            }
            id="unschedule"
            phx-click="unschedule"
          >
            Back to a draft
          </.button>
          <.button
            :if={
              @campaign.status in [:draft, :scheduled, :sending] &&
                ContractCall.can?(@actor, "crm.cancel_campaign")
            }
            id="cancel-campaign"
            phx-click="cancel"
            data-confirm="Cancel this campaign? What is not sent yet will not be."
          >
            Cancel
          </.button>
        </:actions>
      </.record_title>

      <section :if={@campaign.status == :draft} class="space-y-4">
        <.form
          :if={ContractCall.can?(@actor, "crm.edit_campaign")}
          for={@form}
          id="campaign-form"
          phx-submit="save"
          class="space-y-2"
        >
          <.input field={@form[:name]} label="Name" />
          <.input field={@form[:subject]} label="Subject" />
          <.input
            field={@form[:list_id]}
            type="select"
            label="List"
            options={[{"No list", ""} | @list_options]}
          />
          <.input
            field={@form[:body]}
            type="textarea"
            rows="10"
            label="Text, in markdown: [a link](https://…)"
          />
          <.button id="campaign-save">Save the draft</.button>
        </.form>
        <.form
          :if={ContractCall.can?(@actor, "crm.schedule_campaign")}
          for={%{}}
          id="schedule-form"
          phx-submit="schedule"
          class="flex items-end gap-2"
        >
          <.input type="datetime-local" name="send_at" value="" label="Send at (UTC)" />
          <.button id="schedule" variant="primary">Schedule</.button>
        </.form>
      </section>

      <.list :if={@campaign.status != :draft}>
        <:item title="Subject">{@campaign.subject}</:item>
        <:item title="Sends">{Records.at(@campaign.send_at)}</:item>
        <:item title="Queued · sent · failed · skipped">
          <span id="campaign-counters">
            {@campaign.queued} · {@campaign.sent} · {@campaign.failed} · {@campaign.skipped}
          </span>
        </:item>
        <:item title="Opened · clicked · unsubscribed">
          {@campaign.opened} · {@campaign.clicked} · {@campaign.unsubscribed}
        </:item>
      </.list>

      <.table
        :if={@deliveries != []}
        id="deliveries"
        rows={@deliveries}
        row_id={&"delivery-#{&1.delivery_id}"}
      >
        <:col :let={d} label="Person">{@people[d.person_id] || "Someone no longer listed"}</:col>
        <:col :let={d} label="State">{Labels.label(:delivery_state, d.state)}</:col>
        <:col :let={d} label="Why">
          {(d.reason && Labels.label(:skip_reason, d.reason)) || d.failure}
        </:col>
        <:col :let={d} label="Sent">{Records.at(d.sent_at)}</:col>
        <:col :let={d} label="Opened">{Records.at(d.opened_at)}</:col>
      </.table>
    </Layouts.crm>
    """
  end
end
