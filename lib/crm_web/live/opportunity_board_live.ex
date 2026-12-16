defmodule CrmWeb.OpportunityBoardLive do
  @moduledoc """
  The active opportunities by stage, as Twenty's kanban shows them: a column per stage, in the
  domain's order, each with its count and the sum of its amounts, under a band with the board's
  own. A card is dragged to another column, or moved with its menu, which is
  `crm.move_opportunity`; the contract refuses a move to the stage it is in.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}
  alias CrmWeb.OpportunitiesLive

  @impl true
  def mount(_params, _session, socket) do
    schedule_refresh(socket)

    {:ok,
     socket
     |> assign(:page_title, "Opportunities by stage")
     |> assign(:adding, false)
     |> assign(:form, OpportunitiesLive.blank_form())
     |> assign(
       :reconnecting,
       match?(%{"_mounts" => n} when is_integer(n) and n > 0, get_connect_params(socket))
     )
     |> load()}
  end

  defp schedule_refresh(socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh_board, 15_000)
  end

  @impl true
  def handle_info(:refresh_board, socket) do
    schedule_refresh(socket)
    {:noreply, load(socket)}
  end

  defp load(socket) do
    case ContractCall.actor(socket) do
      {:ok, actor} when actor.subject == socket.assigns.actor.subject ->
        socket
        |> refresh_access(actor)
        |> OpportunitiesLive.assign_choices()
        |> board(Crm.Reporting.Forecast.board(actor))

      _ ->
        redirect(socket, to: "/auth/ehos/sign-in")
    end
  end

  defp refresh_access(socket, actor) when actor == socket.assigns.actor, do: socket

  defp refresh_access(socket, actor) do
    navigation = CrmWeb.Navigation.for_view(actor, __MODULE__)

    socket =
      socket
      |> cancel_async(:palette)
      |> assign(actor: actor, navigation: navigation, palette: nil)
      |> CrmWeb.Live.SignedIn.load_favorites()

    if navigation.can_create?,
      do: socket,
      else: assign(socket, adding: false, form: OpportunitiesLive.blank_form())
  end

  defp board(socket, {rows, forecast}) do
    by_stage = Enum.group_by(rows, & &1.stage)

    stages = Labels.choices(:opportunity_stage)

    columns =
      for {{stage, label}, position} <- Enum.with_index(stages, 1) do
        cards = Map.get(by_stage, stage, [])

        %{
          stage: stage,
          label: label,
          cards: cards,
          count: length(cards),
          total: total(cards, forecast),
          position: position,
          of: length(stages)
        }
      end

    socket
    |> assign(:columns, columns)
    |> assign(:summary, %{count: length(rows), total: total(rows, forecast)})
  end

  defp total([], _), do: "—"

  defp total(cards, {:ok, result}) do
    ids = Enum.map(cards, & &1.opportunity_id)
    issues = result.issues |> Map.take(ids) |> Map.values() |> Enum.uniq() |> Enum.sort()

    fx =
      Enum.any?(cards, fn card ->
        code = Records.get(card.amount, :currency_code)
        code in Crm.Reporting.Setting.codes() and code != result.currency
      end)

    [
      amount(ids, issues, result),
      if(fx && result.date, do: "ECB #{result.date}"),
      if(fx && result.delayed, do: "Publication delayed"),
      if(fx && result.failed, do: "Refresh failed")
    ]
    |> join()
  end

  defp total(cards, {:error, :unset}) do
    codes = cards |> Enum.map(&Records.get(&1.amount, :currency_code)) |> Enum.uniq()

    [
      if(nil in codes, do: "Missing amount"),
      if(match?([_, _ | _], List.delete(codes, nil)), do: "Several currencies"),
      "Reporting currency not set"
    ]
    |> join()
  end

  defp total(_, _), do: "Reporting unavailable"

  defp amount(ids, [], result) do
    case Crm.Reporting.Conversion.sum(Enum.map(ids, &Map.fetch!(result.lines, &1))) do
      :incomplete -> "Incomplete · Total out of range"
      sum -> Records.money(%{amount_micros: sum, currency_code: result.currency})
    end
  end

  defp amount(_, issues, _), do: join(["Incomplete" | Enum.map(issues, &reason/1)])
  defp reason(:missing_amount), do: "Missing amount"
  defp reason(:missing_quote), do: "Missing exchange rate"
  defp reason(:unsupported), do: "Unsupported currency"
  defp reason(:overflow), do: "Amount out of range"
  defp join(parts), do: parts |> Enum.reject(&is_nil/1) |> Enum.join(" · ")

  @impl true
  def handle_event("draft", %{"opportunity" => params} = event, socket) do
    socket = assign(socket, :reconnecting, false)

    case OpportunitiesLive.editor(socket, event) do
      {:ok, _actor, key} ->
        {:noreply, assign(socket, adding: true, form: OpportunitiesLive.draft_form(params, key))}

      {:error, socket} ->
        {:noreply, socket}
    end
  end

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

  def handle_event("add", event, socket) do
    case OpportunitiesLive.create(socket, event) do
      {:ok, _receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Opportunity created")
         |> assign(adding: false, form: OpportunitiesLive.blank_form())
         |> load()}

      {:error, socket} ->
        {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :can_move?, ContractCall.can?(assigns.actor, "crm.move_opportunity"))

    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-currency-dollar">Opportunities by stage</:title>
      <:actions>
        <.view_switch label="View">
          <:option id="to-table" path={~p"/opportunities"}>Table</:option>
          <:option path={~p"/opportunities/board"} on>By stage</:option>
        </.view_switch>
        <.button
          :if={@navigation.can_create?}
          id="add-opportunity"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Create an opportunity
        </.button>
      </:actions>

      <:toolbar>
        <dl
          id="board-summary"
          class="-mx-4 -my-2.5 grid gap-px bg-line-faint sm:grid-cols-[1fr_2fr] md:-mx-6"
        >
          <div class="flex min-w-0 flex-col gap-1 bg-surface-2 px-4 py-3.5 md:px-6">
            <dt>
              <.group_label>Opportunities</.group_label>
            </dt>
            <dd class="text-[22px] font-medium tracking-[-.01em]">{@summary.count}</dd>
          </div>
          <div class="flex min-w-0 flex-col gap-1 bg-surface-2 px-4 py-3.5 md:px-6">
            <dt>
              <.group_label>Total amount · Forecast</.group_label>
            </dt>
            <dd class="text-sm font-medium break-words tabular-nums">
              {@summary.total}
            </dd>
          </div>
        </dl>
      </:toolbar>

      <%!-- LiveView matches the previous open draft by form id during reconnect. --%>
      <form
        :if={@reconnecting && !@adding && @navigation.can_create?}
        id="opportunity-form"
        phx-change="draft"
        hidden
      >
      </form>
      <OpportunitiesLive.opportunity_form
        :if={@adding}
        editor={@actor.subject}
        change="draft"
        form={@form}
        company_options={@company_options}
        person_options={@person_options}
      />

      <div id="board" phx-hook={@can_move? && ".Board"} class="overflow-x-auto pb-4 md:-mt-2">
        <div class="flex min-w-max items-start gap-3">
          <section
            :for={column <- @columns}
            id={"column-#{column.stage}"}
            data-stage={column.stage}
            aria-label={column.label}
            class="flex w-66 shrink-0 flex-col gap-2 rounded-[8px] border border-line-faint bg-surface-1 p-2.5"
          >
            <header class="flex items-center gap-2 px-1 pt-0.5">
              <span class="flex gap-0.5" aria-hidden="true">
                <span
                  :for={step <- 1..column.of}
                  class={[
                    "h-3 w-1",
                    if(step <= column.position, do: "bg-accent-ink", else: "bg-line-soft")
                  ]}
                />
              </span>
              <h2 class="flex-1 text-[13px] font-medium">{column.label}</h2>
              <span class="text-[12px] tabular-nums text-fg-tertiary">{column.count}</span>
            </header>
            <p class="border-b border-line-faint px-1 pb-1.5 text-[12px] tabular-nums text-fg-secondary">
              {column.total}
            </p>
            <article
              :for={card <- column.cards}
              id={"card-#{card.opportunity_id}"}
              data-id={card.opportunity_id}
              draggable={to_string(@can_move?)}
              class={[
                "flex flex-col gap-2 rounded-[8px] border border-line-faint bg-surface-3 p-3 transition-colors hover:border-line-strong",
                @can_move? && "cursor-grab"
              ]}
            >
              <.record_name
                name={Records.name(card.name, "Unnamed opportunity")}
                path={~p"/opportunities/#{card.opportunity_id}"}
              />
              <div
                :if={card.amount || card.close_date}
                class="flex items-center justify-between gap-2 text-[12px] tabular-nums"
              >
                <span>{Records.money(card.amount)}</span>
                <span class="text-fg-tertiary">{Records.day(card.close_date)}</span>
              </div>
              <div
                :if={@companies[card.company_id] || @people[card.point_of_contact_id]}
                class="flex flex-wrap gap-1.5"
              >
                <.chip :if={@companies[card.company_id]}>{@companies[card.company_id]}</.chip>
                <.chip :if={@people[card.point_of_contact_id]}>
                  {@people[card.point_of_contact_id]}
                </.chip>
              </div>
              <.form
                :if={@can_move?}
                for={%{}}
                id={"move-#{card.opportunity_id}"}
                phx-change="move"
                phx-auto-recover="ignore"
                class="[&_.fieldset]:mb-0 [&_.fieldset]:py-0"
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
