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
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-paper-airplane" back={~p"/campaigns"} parent="Campaigns">
        <span id="record-title">{@campaign.name}</span>
      </:title>
      <:actions>
        <.chip>
          <CrmWeb.CampaignsLive.campaign_status id="campaign-status" status={@campaign.status} />
        </.chip>
        <.button
          :if={@campaign.status == :scheduled && ContractCall.can?(@actor, "crm.unschedule_campaign")}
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
          class="btn btn-ghost"
        >
          Cancel
        </.button>
      </:actions>

      <div
        :if={@campaign.status == :draft}
        class="grid items-start gap-4 lg:grid-cols-[minmax(0,1fr)_22rem]"
      >
        <.panel :if={ContractCall.can?(@actor, "crm.edit_campaign")} class="p-4">
          <.group_label class="mb-1">The message</.group_label>
          <.form for={@form} id="campaign-form" phx-submit="save">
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
        </.panel>
        <.panel :if={ContractCall.can?(@actor, "crm.schedule_campaign")} class="p-4">
          <.group_label class="mb-1">Sending</.group_label>
          <.form for={%{}} id="schedule-form" phx-submit="schedule">
            <.input type="datetime-local" name="send_at" value="" label="Send at (UTC)" />
            <.button id="schedule" variant="primary">
              <.icon name="hero-paper-airplane" /> Schedule
            </.button>
          </.form>
        </.panel>
      </div>

      <div :if={@campaign.status != :draft} class="grid items-start gap-4 lg:grid-cols-2">
        <.panel class="flex flex-col gap-1.5 p-4">
          <.group_label>
            {Labels.label(:campaign_status, @campaign.status)}, {Records.at(@campaign.send_at)}
          </.group_label>
          <h2 class="text-[18px] font-medium">{@campaign.name}</h2>
          <p class="text-fg-secondary">Subject: {@campaign.subject}</p>
          <p :if={list_name(@list_options, @campaign.list_id)} class="text-fg-secondary">
            List: {list_name(@list_options, @campaign.list_id)}
          </p>
          <dl id="campaign-counters" class="mt-2 grid grid-cols-2 gap-3 sm:grid-cols-4">
            <div :for={{label, value} <- counters(@campaign)} class="flex flex-col gap-0.5">
              <dt>
                <.group_label>{label}</.group_label>
              </dt>
              <dd class="text-[22px] font-medium tracking-[-.01em]">{value}</dd>
            </div>
          </dl>
        </.panel>
        <.panel id="campaign-funnel" class="flex flex-col gap-2.5 p-4">
          <.group_label>Funnel</.group_label>
          <div
            :for={{label, value} <- funnel(@campaign)}
            class="grid grid-cols-[6rem_minmax(0,1fr)_3.5rem] items-center gap-2.5"
          >
            <span class="text-fg-secondary">{label}</span>
            <span class="h-3.5 bg-canvas">
              <span
                class={["block h-full", if(label == "Clicked", do: "bg-accent-ink", else: "bg-fg")]}
                style={"width: #{share(value, @campaign.queued)}%"}
              ></span>
            </span>
            <span class="text-right text-[12px] tabular-nums">{value}</span>
          </div>
        </.panel>
      </div>

      <section :if={@deliveries != []} class="flex flex-col gap-2">
        <.group_label>
          Deliveries <span class="tabular-nums">{length(@deliveries)}</span>
        </.group_label>
        <.table id="deliveries" rows={@deliveries} row_id={&"delivery-#{&1.delivery_id}"}>
          <:col :let={d} label="Person">
            <span class="inline-flex items-center gap-1.5">
              <.initial label={@people[d.person_id] || "?"} shape={:round} />
              {@people[d.person_id] || "Someone no longer listed"}
            </span>
          </:col>
          <:col :let={d} label="State">
            <.chip>{Labels.label(:delivery_state, d.state)}</.chip>
          </:col>
          <:col :let={d} label="Why">
            <span class="block min-w-56 whitespace-normal text-fg-secondary">
              {(d.reason && Labels.label(:skip_reason, d.reason)) || d.failure}
            </span>
          </:col>
          <:col :let={d} label="Sent" num>{Records.at(d.sent_at)}</:col>
          <:col :let={d} label="Opened" num>{Records.at(d.opened_at)}</:col>
        </.table>
      </section>
    </Layouts.crm>
    """
  end

  defp counters(c),
    do: [{"Queued", c.queued}, {"Sent", c.sent}, {"Failed", c.failed}, {"Skipped", c.skipped}]

  defp funnel(c),
    do: [
      {"Queued", c.queued},
      {"Sent", c.sent},
      {"Opened", c.opened},
      {"Clicked", c.clicked},
      {"Unsubscribed", c.unsubscribed}
    ]

  defp share(_value, 0), do: 0
  defp share(value, total), do: min(100, round(value * 100 / total))

  defp list_name(_options, nil), do: nil

  defp list_name(options, id),
    do:
      Enum.find_value(options, fn
        {name, ^id} -> name
        _ -> nil
      end)
end
