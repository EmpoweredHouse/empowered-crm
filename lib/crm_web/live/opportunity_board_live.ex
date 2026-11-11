defmodule CrmWeb.OpportunityBoardLive do
  @moduledoc """
  The active opportunities by stage, as Twenty's kanban shows them: a column per stage, in the
  domain's order. A card is dragged to another column, or moved with its menu, which is
  `crm.move_opportunity`; the contract refuses a move to the stage it is in.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}
  alias CrmWeb.OpportunitiesLive

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Opportunities by stage")
     |> assign(:adding, false)
     |> assign(:form, OpportunitiesLive.blank_form())
     |> OpportunitiesLive.assign_choices()
     |> load()}
  end

  defp load(socket) do
    rows = ContractCall.rows(socket, "crm.list_opportunities")
    by_stage = Enum.group_by(rows, & &1.stage)

    columns =
      for {stage, label} <- Labels.choices(:opportunity_stage) do
        cards = Map.get(by_stage, stage, [])
        %{stage: stage, label: label, cards: cards, count: length(cards), total: total(cards)}
      end

    assign(socket, :columns, columns)
  end

  # The column's amounts added up, when they are all in one currency.
  defp total(cards) do
    case cards |> Enum.map(& &1.amount) |> Enum.reject(&is_nil/1) do
      [] ->
        nil

      amounts ->
        case amounts |> Enum.map(&Records.get(&1, :currency_code)) |> Enum.uniq() do
          [code] ->
            micros = amounts |> Enum.map(&Records.get(&1, :amount_micros)) |> Enum.sum()
            Records.money(%{amount_micros: micros, currency_code: code})

          _several ->
            nil
        end
    end
  end

  @impl true
  def handle_event("move", %{"opportunity_id" => id, "stage" => stage}, socket) do
    case Labels.parse(:opportunity_stage, stage) do
      nil ->
        {:noreply, socket}

      stage ->
        case ContractCall.command(socket, "crm.move_opportunity", %{
               opportunity_id: id,
               stage: stage
             }) do
          {:ok, _} -> {:noreply, load(socket)}
          {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
        end
    end
  end

  def handle_event("toggle_add", _params, socket),
    do:
      {:noreply,
       assign(socket, adding: !socket.assigns.adding, form: OpportunitiesLive.blank_form())}

  def handle_event("add", %{"opportunity" => params}, socket) do
    case ContractCall.command(
           socket,
           "crm.create_opportunity",
           OpportunitiesLive.input(params, socket)
         ) do
      {:ok, _receipt} ->
        {:noreply,
         socket |> put_flash(:info, "Opportunity created") |> assign(:adding, false) |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :opportunity))}
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :can_move?, ContractCall.can?(assigns.actor, "crm.move_opportunity"))

    ~H"""
    <Layouts.crm flash={@flash} current={:opportunities} favorites={@favorites}>
      <:title icon="hero-currency-dollar">Opportunities by stage</:title>
      <:actions>
        <.view_switch label="View">
          <:option id="to-table" path={~p"/opportunities"}>Table</:option>
          <:option path={~p"/opportunities/board"} on>By stage</:option>
        </.view_switch>
        <.button
          :if={ContractCall.can?(@actor, "crm.create_opportunity")}
          id="add-opportunity"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Create an opportunity
        </.button>
      </:actions>

      <OpportunitiesLive.opportunity_form
        :if={@adding}
        form={@form}
        company_options={@company_options}
        person_options={@person_options}
      />

      <div id="board" phx-hook={@can_move? && ".Board"} class="flex gap-4 overflow-x-auto pb-4">
        <section
          :for={column <- @columns}
          id={"column-#{column.stage}"}
          data-stage={column.stage}
          class="flex w-64 shrink-0 flex-col gap-2 rounded border border-line-faint bg-surface-1 p-3"
        >
          <header class="flex items-baseline justify-between">
            <h2 class="eh-h3">{column.label}</h2>
            <span class="eh-caption text-fg-tertiary">{column.count}</span>
          </header>
          <p :if={column.total} class="eh-caption text-fg-tertiary">{column.total}</p>
          <article
            :for={card <- column.cards}
            id={"card-#{card.opportunity_id}"}
            data-id={card.opportunity_id}
            draggable={to_string(@can_move?)}
            class="space-y-1 rounded border border-line-faint bg-surface-2 p-3"
          >
            <.link navigate={~p"/opportunities/#{card.opportunity_id}"} class="eh-body">
              {Records.name(card.name, "Unnamed opportunity")}
            </.link>
            <p class="eh-caption text-fg-tertiary">
              {[@companies[card.company_id], Records.money(card.amount)]
              |> Enum.reject(&is_nil/1)
              |> Enum.join(" · ")}
            </p>
            <.form
              :if={@can_move?}
              for={%{}}
              id={"move-#{card.opportunity_id}"}
              phx-change="move"
            >
              <input type="hidden" name="opportunity_id" value={card.opportunity_id} />
              <.input
                type="select"
                name="stage"
                value={Atom.to_string(card.stage)}
                options={Labels.options(:opportunity_stage)}
                aria-label="Move to a stage"
                class="select select-xs w-full"
              />
            </.form>
          </article>
        </section>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".Board">
        export default {
          mounted() {
            this.el.addEventListener("dragstart", (e) => {
              const card = e.target.closest("[data-id]")
              if (card) e.dataTransfer.setData("text/plain", card.dataset.id)
            })
            this.el.addEventListener("dragover", (e) => {
              if (e.target.closest("[data-stage]")) e.preventDefault()
            })
            this.el.addEventListener("drop", (e) => {
              const column = e.target.closest("[data-stage]")
              const id = e.dataTransfer.getData("text/plain")
              if (column && id) {
                e.preventDefault()
                this.pushEvent("move", {opportunity_id: id, stage: column.dataset.stage})
              }
            })
          }
        }
      </script>
    </Layouts.crm>
    """
  end
end
