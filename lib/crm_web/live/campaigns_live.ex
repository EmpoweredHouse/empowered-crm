defmodule CrmWeb.CampaignsLive do
  @moduledoc """
  Campaigns and the lists they go to: a campaign is written here and opened on its own page; a
  list is created here and people are put on it and taken off it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @impl true
  def mount(_params, _session, socket) do
    people = ContractCall.rows(socket, "crm.list_people")

    {:ok,
     socket
     |> assign(:page_title, "Campaigns")
     |> assign(:people, Map.new(people, &{&1.person_id, Records.person_name(&1)}))
     |> assign(:person_options, for(p <- people, do: {Records.person_name(p), p.person_id}))
     |> load()}
  end

  defp load(socket) do
    socket
    |> assign(:campaigns, ContractCall.rows(socket, "crm.list_campaigns"))
    |> assign(:lists, ContractCall.rows(socket, "crm.list_lists"))
  end

  @impl true
  def handle_event("add_campaign", %{"campaign" => %{"name" => name}}, socket) do
    case ContractCall.command(socket, "crm.create_campaign", %{
           name: Records.blank(name) || "Untitled campaign"
         }) do
      {:ok, r} -> {:noreply, push_navigate(socket, to: ~p"/campaigns/#{r.identity.campaign_id}")}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("add_list", %{"list" => %{"name" => name}}, socket),
    do: command(socket, "crm.create_list", %{name: Records.blank(name) || "Untitled list"})

  def handle_event("add_member", %{"list" => list, "person" => person}, socket),
    do: command(socket, "crm.add_to_list", %{list_id: list, person_id: person})

  def handle_event("remove_member", %{"list" => list, "person" => person}, socket),
    do: command(socket, "crm.remove_from_list", %{list_id: list, person_id: person})

  defp command(socket, name, input) do
    case ContractCall.command(socket, name, input) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} current={:campaigns} favorites={@favorites}>
      <:title icon="hero-paper-airplane" count={length(@campaigns)}>Campaigns</:title>

      <.form
        :if={ContractCall.can?(@actor, "crm.create_campaign")}
        for={%{}}
        as={:campaign}
        id="campaign-form"
        phx-submit="add_campaign"
        class="flex items-end gap-2"
      >
        <.input type="text" name="campaign[name]" value="" label="New campaign" />
        <.button id="campaign-add" variant="primary">Write it</.button>
      </.form>

      <.empty :if={@campaigns == []} id="campaigns-empty">No campaigns yet.</.empty>
      <.table id="campaigns" rows={@campaigns} row_id={&"campaign-#{&1.campaign_id}"}>
        <:col :let={c} label="Campaign">
          <.link navigate={~p"/campaigns/#{c.campaign_id}"}>{c.name}</.link>
        </:col>
        <:col :let={c} label="Status">
          <span class="badge">{Labels.label(:campaign_status, c.status)}</span>
        </:col>
        <:col :let={c} label="Sends">{Records.at(c.send_at)}</:col>
        <:col :let={c} label="Sent">{c.sent}/{c.queued}</:col>
        <:col :let={c} label="Opened">{c.opened}</:col>
      </.table>

      <section id="lists" class="space-y-3">
        <h2 class="eh-h3">Lists</h2>
        <.form
          :if={ContractCall.can?(@actor, "crm.create_list")}
          for={%{}}
          id="list-form"
          phx-submit="add_list"
          class="flex items-end gap-2"
        >
          <.input type="text" name="list[name]" value="" label="New list" />
          <.button id="list-add">Create</.button>
        </.form>
        <article
          :for={list <- @lists}
          id={"list-#{list.list_id}"}
          class="space-y-2 rounded border border-line-faint bg-surface-1 p-3"
        >
          <h3 class="eh-body">{list.name} · {length(list.member_ids)} people</h3>
          <ul class="flex flex-wrap gap-2">
            <li
              :for={person <- list.member_ids}
              class="flex items-center gap-1 rounded border border-line-faint px-2"
            >
              {@people[person] || "Someone no longer listed"}
              <button
                :if={ContractCall.can?(@actor, "crm.remove_from_list")}
                type="button"
                phx-click="remove_member"
                phx-value-list={list.list_id}
                phx-value-person={person}
                class="btn btn-ghost btn-xs"
                aria-label="Take off the list"
              >
                <.icon name="hero-x-mark-micro" class="size-3" />
              </button>
            </li>
          </ul>
          <.form
            :if={ContractCall.can?(@actor, "crm.add_to_list")}
            for={%{}}
            id={"add-member-#{list.list_id}"}
            phx-submit="add_member"
            class="flex items-end gap-2"
          >
            <input type="hidden" name="list" value={list.list_id} />
            <.input
              type="select"
              name="person"
              value=""
              options={@person_options}
              prompt="Choose a person"
            />
            <.button>Add</.button>
          </.form>
        </article>
      </section>
    </Layouts.crm>
    """
  end
end
