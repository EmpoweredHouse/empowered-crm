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
      <:actions>
        <.form
          :if={ContractCall.can?(@actor, "crm.create_campaign")}
          for={%{}}
          as={:campaign}
          id="campaign-form"
          phx-submit="add_campaign"
          class="flex items-center gap-2"
        >
          <input
            type="text"
            name="campaign[name]"
            value=""
            placeholder="New campaign's name"
            aria-label="New campaign's name"
            class="input input-sm h-9 w-56"
          />
          <.button id="campaign-add" variant="primary">
            <.icon name="hero-plus" /> Write it
          </.button>
        </.form>
      </:actions>

      <.empty :if={@campaigns == []} id="campaigns-empty">No campaigns yet.</.empty>
      <.table
        :if={@campaigns != []}
        id="campaigns"
        rows={@campaigns}
        row_id={&"campaign-#{&1.campaign_id}"}
      >
        <:col :let={c} label="Campaign">
          <.link
            navigate={~p"/campaigns/#{c.campaign_id}"}
            class="flex flex-col py-1.5 hover:underline"
          >
            <span class="font-medium">{c.name}</span>
            <span :if={list_name(@lists, c.list_id)} class="text-[12px] text-fg-tertiary">
              {list_name(@lists, c.list_id)}
            </span>
          </.link>
        </:col>
        <:col :let={c} label="Status"><.campaign_status status={c.status} /></:col>
        <:col :let={c} label="Recipients" num>{c.queued}</:col>
        <:col :let={c} label="Sent" num>{c.sent}</:col>
        <:col :let={c} label="Opened" num>{c.opened}</:col>
        <:col :let={c} label="Clicked" num>{c.clicked}</:col>
        <:col :let={c} label="Unsub" num>{c.unsubscribed}</:col>
        <:col :let={c} label="Sends" num>{Records.at(c.send_at)}</:col>
      </.table>

      <section id="lists" class="flex flex-col gap-3">
        <div class="flex flex-wrap items-center gap-3">
          <.mono_label class="flex-1">
            Lists <span class="tabular-nums">{length(@lists)}</span>
          </.mono_label>
          <.form
            :if={ContractCall.can?(@actor, "crm.create_list")}
            for={%{}}
            id="list-form"
            phx-submit="add_list"
            class="flex items-center gap-2"
          >
            <input
              type="text"
              name="list[name]"
              value=""
              placeholder="New list's name"
              aria-label="New list's name"
              class="input input-sm h-9 w-48"
            />
            <.button id="list-add" class="btn btn-sm h-9">Create</.button>
          </.form>
        </div>
        <div class="grid gap-4 md:grid-cols-2">
          <.panel
            :for={list <- @lists}
            id={"list-#{list.list_id}"}
            class="flex flex-col gap-3 p-4"
          >
            <h3 class="flex items-center justify-between gap-2">
              <span class="font-medium">{list.name}</span>
              <span class="text-[12px] tabular-nums text-fg-tertiary">
                {length(list.member_ids)} {if(length(list.member_ids) == 1,
                  do: "person",
                  else: "people"
                )}
              </span>
            </h3>
            <ul :if={list.member_ids != []} class="flex flex-wrap gap-1.5">
              <li
                :for={person <- list.member_ids}
                class="flex items-center gap-1.5 rounded-md border border-line-soft bg-surface-2 py-0.5 pr-0.5 pl-1"
              >
                <.initial label={@people[person] || "?"} shape={:round} />
                {@people[person] || "Someone no longer listed"}
                <button
                  :if={ContractCall.can?(@actor, "crm.remove_from_list")}
                  type="button"
                  phx-click="remove_member"
                  phx-value-list={list.list_id}
                  phx-value-person={person}
                  class="btn btn-ghost btn-xs btn-square"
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
              class="flex items-center gap-2 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
            >
              <input type="hidden" name="list" value={list.list_id} />
              <div class="min-w-0 flex-1">
                <.input
                  type="select"
                  name="person"
                  value=""
                  options={@person_options}
                  prompt="Choose a person"
                  aria-label="A person to add"
                  class="select select-sm w-full"
                />
              </div>
              <.button class="btn btn-sm">Add</.button>
            </.form>
          </.panel>
        </div>
      </section>
    </Layouts.crm>
    """
  end

  defp list_name(_lists, nil), do: nil

  defp list_name(lists, id),
    do: Enum.find_value(lists, &(&1.list_id == id && &1.name))

  @doc "A campaign's status, with a mark of how it stands: lime once sent, coral when it went wrong."
  attr :status, :atom, required: true
  attr :id, :string, default: nil

  def campaign_status(assigns) do
    ~H"""
    <span id={@id} class="inline-flex items-center gap-1.5 whitespace-nowrap">
      <span class={[
        "size-1.5 shrink-0",
        case @status do
          :sent -> "bg-accent-ink"
          s when s in [:sending, :scheduled] -> "bg-fg-secondary"
          s when s in [:sent_with_errors, :cancelled] -> "bg-error-ink"
          _draft -> "bg-line-strong"
        end
      ]} />
      {Labels.label(:campaign_status, @status)}
    </span>
    """
  end
end
