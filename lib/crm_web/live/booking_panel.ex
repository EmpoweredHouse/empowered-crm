defmodule CrmWeb.BookingPanel do
  @moduledoc "Review a register number and source revisions before accepting a complete replacement."
  use CrmWeb, :live_component
  alias CrmWeb.ContractCall, as: Call
  alias Crm.Bookings

  @impl true
  def update(%{recheck: true}, socket) do
    schedule(socket.assigns.id)
    {:ok, recheck(socket)}
  end

  def update(assigns, socket) do
    if connected?(socket) and not Map.has_key?(socket.assigns, :actions), do: schedule(assigns.id)
    socket = assign(socket, assigns)
    {:ok, refresh(socket)}
  end

  defp schedule(id),
    do: Phoenix.LiveView.send_update_after(__MODULE__, [id: id, recheck: true], 30_000)

  defp recheck(socket) do
    a = socket.assigns
    fresh = refresh(socket)

    if a.actor == fresh.assigns.actor and current?(a),
      do: assign(socket, summary: fresh.assigns.summary),
      else: fresh
  end

  defp current?(%{review: %{order: %{} = order}, actor: actor}),
    do: Call.row(actor, "crm.find_booking", %{booking_id: order.booking_id}) == order

  defp current?(_), do: true

  defp refresh(socket) do
    a = socket.assigns

    actor =
      case Call.actor(a.session) do
        {:ok, actor} -> actor
        _ -> nil
      end

    actions = Enum.filter(Bookings.writes() ++ Bookings.reads(), &Bookings.allowed?(actor, &1))

    summary =
      if a.company && "crm.find_company_abv" in actions,
        do: Call.row(actor, "crm.find_company_abv", %{company_id: a.company, surface: "detail"})

    assign(socket,
      actions: actions,
      actor: actor,
      summary: summary,
      review: nil,
      notice: nil,
      key: Ecto.UUID.generate()
    )
  end

  @impl true
  def handle_event(event, params, socket) do
    a = socket.assigns

    if Call.actor(a.session) == {:ok, a.actor} and a.actor != nil and current?(a) do
      {:noreply, dispatch(event, params, socket)}
    else
      {:noreply, refresh(socket)}
    end
  end

  defp dispatch("lookup", %{"booking_id" => id}, socket) do
    a = socket.assigns

    with true <-
           is_binary(a.company) and Bookings.Terms.id?(id) and "crm.find_booking" in a.actions,
         {:ok, order} <- Call.query(a.actor, "crm.find_booking", %{booking_id: id}),
         true <- is_nil(order) or order.status == :confirmed do
      options = Call.rows(a.actor, "crm.list_opportunities", %{company_id: a.company})

      pairs =
        Bookings.locked(fn ->
          for o <- options,
              pair = Bookings.pair(%{company_id: a.company, opportunity_id: o.opportunity_id}),
              pair && pair.linked,
              into: %{},
              do: {o.opportunity_id, {o.name, pair}}
        end)

      action = if order, do: "crm.correct_booking", else: "crm.confirm_booking"

      review = %{
        id: id,
        order: order,
        action: action,
        pairs: pairs,
        proposal: nil,
        lines: lines(order)
      }

      assign(socket, review: review, notice: nil, key: Ecto.UUID.generate())
    else
      _ -> error(socket)
    end
  end

  defp dispatch(
         "review",
         %{"opportunity_id" => oid, "lines_json" => text, "effective_date" => date} = p,
         socket
       ) do
    a = socket.assigns

    with %{action: action} = r <- a.review,
         true <- action in a.actions,
         {_, pair} <- r.pairs[oid],
         {:ok, day} <- Date.from_iso8601(date),
         {:ok, lines} <- parse(a.actor, text),
         raw = Jason.encode!(%{format: 1, lines: lines}),
         {:ok, _} <- Bookings.Terms.parse(raw) do
      input = %{
        booking_id: r.id,
        company_id: a.company,
        opportunity_id: oid,
        expected_company_version: pair.company_version,
        expected_opportunity_version: pair.opportunity_version,
        expected_revision: 0,
        effective_date: Date.to_iso8601(day),
        lines_json: raw
      }

      proposal = prior(input, r.order, p["reason"])
      assign(socket, review: %{r | proposal: proposal, lines: text}, notice: nil)
    else
      _ ->
        assign(socket,
          notice: "Check the opportunity, date and each line against the format below."
        )
    end
  end

  defp dispatch(
         "accept",
         %{"confirmed" => "yes"},
         %{assigns: %{review: %{proposal: %{} = p} = r}} = socket
       ),
       do: submit(socket, r.action, p)

  defp dispatch(
         "withdraw",
         %{"confirmed" => "yes", "reason" => reason},
         %{assigns: %{review: %{order: %{} = o}}} = socket
       ) do
    submit(socket, "crm.withdraw_booking", %{
      booking_id: o.booking_id,
      company_id: o.company_id,
      opportunity_id: o.opportunity_id,
      expected_company_version: o.company_version,
      expected_opportunity_version: o.opportunity_version,
      expected_revision: o.revision,
      reason: reason
    })
  end

  defp dispatch("year", %{"year" => year}, %{assigns: %{company: nil} = a} = socket) do
    with true <- Regex.match?(~r/\A[0-9]{4}\z/, year),
         {:ok, current} <-
           Call.query(a.actor, "crm.find_booking_day_benchmark", %{benchmark_id: year}) do
      assign(socket,
        review: %{year: year, current: current},
        key: Ecto.UUID.generate(),
        notice: nil
      )
    else
      _ -> error(socket)
    end
  end

  defp dispatch(
         "plan",
         %{"confirmed" => "yes", "days" => days, "source_code" => code},
         %{assigns: %{review: %{year: y, current: plan}}} = socket
       ) do
    case is_binary(days) and byte_size(days) <= 3 and Integer.parse(days) do
      {n, ""} ->
        submit(socket, "crm.set_booking_day_benchmark", %{
          benchmark_id: y,
          expected_revision: if(plan, do: plan.revision, else: 0),
          annual_days: n,
          source_code: code
        })

      _ ->
        error(socket)
    end
  end

  defp dispatch("back", _, %{assigns: %{review: %{proposal: _} = r}} = socket),
    do: assign(socket, review: %{r | proposal: nil})

  defp dispatch(_, _, socket), do: error(socket)

  defp error(socket),
    do:
      assign(refresh(socket),
        notice: "Unavailable or already withdrawn. Check access and reload the source."
      )

  defp submit(socket, action, p) do
    case Call.command(
           socket.assigns.session,
           action,
           Map.put(p, :confirmed, true),
           socket.assigns.key
         ) do
      {:ok, _} ->
        assign(refresh(socket),
          notice: "Saved. Look up the current revision before another change."
        )

      {:error, msg} ->
        assign(refresh(socket), notice: msg <> " Reload and review before trying again.")
    end
  end

  defp prior(p, nil, _), do: p

  defp prior(p, o, reason),
    do:
      Map.merge(p, %{
        expected_revision: o.revision,
        expected_prior_company_version: o.company_version,
        expected_prior_opportunity_version: o.opportunity_version,
        reason: reason
      })

  defp lines(nil), do: ""

  defp lines(order) do
    Enum.map_join(Jason.decode!(order.lines_json)["lines"], "\n", fn l ->
      amount =
        Decimal.to_string(
          Decimal.div(Decimal.new(l["amount_micros"]), Decimal.new(1_000_000)),
          :normal
        )

      Enum.join(
        [
          l["line_id"],
          l["kind"],
          l["starts_on"],
          l["basis"],
          amount,
          l["currency_code"],
          l["months"] || "indefinite"
        ],
        " "
      )
    end)
  end

  defp parse(actor, text) when byte_size(text) <= 65536 do
    lines = String.split(text, "\n", trim: true)
    if length(lines) in 1..100, do: {:ok, Enum.map(lines, &line(actor, String.split(&1)))}
  catch
    :invalid -> :invalid
  end

  defp parse(_, _), do: :invalid

  defp line(actor, [id, kind, date, basis, amount, code, period]) do
    with true <- byte_size(period) <= 10,
         %{} = money <- CrmWeb.Live.Records.money(amount, code),
         {:ok, day} <- Date.from_iso8601(date) do
      l = Map.merge(money, %{line_id: id, kind: kind, starts_on: date, basis: basis})

      term =
        case Integer.parse(period) do
          {n, ""} -> Map.merge(l, %{term: "fixed", months: n})
          _ when period == "indefinite" -> Map.put(l, :term, "indefinite")
          _ -> throw(:invalid)
        end

      if basis == "daily", do: pin(actor, term, Calendar.strftime(day, "%Y")), else: term
    else
      _ -> throw(:invalid)
    end
  end

  defp line(_, _), do: throw(:invalid)

  defp pin(actor, line, year) do
    case Call.query(actor, "crm.find_booking_day_benchmark", %{benchmark_id: year}) do
      {:ok, nil} -> Map.put(line, :benchmark_revision, 0)
      {:ok, plan} -> Map.put(line, :benchmark_revision, plan.revision)
      _ -> throw(:invalid)
    end
  end

  @spec label(map()) :: binary()
  def label(%{state: :known} = r) do
    money =
      CrmWeb.Live.Records.money(%{amount_micros: r.total_micros, currency_code: r.currency_code})

    Enum.join(
      Enum.filter(
        [
          money,
          r.publication_date && "ECB #{r.publication_date}",
          r.delayed && "delayed",
          r.refresh_failed && "refresh failed"
        ],
        & &1
      ),
      " · "
    )
  end

  def label(%{state: state}), do: String.capitalize(to_string(state))

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 px-2 py-3 text-sm">
      <p :if={@summary}><strong>Annualized booking value</strong><br />{label(@summary)}</p>
      <p :if={@notice} role="status">{@notice}</p>
      <div :if={!@company and "crm.find_booking_day_benchmark" in @actions}>
        <h2 class="font-semibold">Annual billable days per full-time position</h2>
        <form id="plan-year" phx-submit="year" phx-target={@myself}>
          <label>Start year <input class="input" name="year" pattern="[0-9]{4}" required /></label>
          <button class="btn">Look up plan</button>
        </form>
        <div :if={@review}>
          <p>
            {@review.year} · {if @review.current,
              do:
                "#{@review.current.annual_days} days · #{@review.current.source_code} · revision #{@review.current.revision}",
              else: "No plan"}
          </p>
          <form
            :if={"crm.set_booking_day_benchmark" in @actions}
            id="plan-save"
            phx-target={@myself}
            phx-submit="plan"
            class="grid gap-2"
          >
            <label>Billable days
            <input class="input" name="days" type="number" min="1" max="366" required /></label>
            <label>Operating plan code (plan-YYYY or plan-YYYY-N)
            <input class="input" name="source_code" required /></label>
            <label><input type="checkbox" name="confirmed" value="yes" required />
            I checked the approved annual plan. Existing orders keep their pins.</label>
            <button class="btn">Save annual plan</button>
          </form>
        </div>
      </div>
      <div :if={@company && "crm.find_booking" in @actions} class="grid gap-2">
        <h2 class="font-semibold">Accepted orders</h2>
        <form id="order-lookup" phx-target={@myself} phx-submit="lookup">
          <label>Permanent register number<input
            class="input w-full"
            name="booking_id"
            pattern="[a-z0-9-]{1,64}"
            required
          /></label>
          <p>Use only the original nonpersonal number. Never invent one.</p>
          <button class="btn">Look up or enter order</button>
        </form>
        <div :if={@review} class="space-y-3">
          <strong>{@review.id}</strong>
          <div :if={@review.order}>
            Revision {@review.order.revision} · {@review.order.effective_date}
            <p :if={@review.order.company_id != @company}>
              Currently assigned to another company. Saving here transfers the order.
            </p>
            <pre class="whitespace-pre-wrap break-all">{lines(@review.order)}</pre>
            <p :for={pin <- Jason.decode!(@review.order.benchmark_pins_json)}>
              {pin["benchmark_id"]} · {pin["annual_days"] || "Missing"} days · revision {pin[
                "revision"
              ]}
            </p>
          </div>
          <form
            :if={@review.action in @actions and !@review.proposal}
            id="order-review"
            class="grid gap-2"
            phx-target={@myself}
            phx-submit="review"
          >
            <label>Opportunity<select class="select w-full" name="opportunity_id" required>
              <option value="">Select a linked opportunity</option>
              <option :for={{id, {name, _}} <- @review.pairs} value={id}>{name || id}</option>
            </select></label>
            <label>Date confirmed<input
              class="input w-full"
              type="date"
              name="effective_date"
              required
              value={@review.order && @review.order.effective_date}
            /></label>
            <label>One line per project or full-time position<textarea
              class="textarea w-full"
              name="lines_json"
              rows="4"
              required
            >{@review.lines}</textarea></label>
            <p>
              Enter ID, fixed_project or ta_position, start date, monthly or daily, rate, currency and months. Only positions can be daily or indefinite.
            </p>
            <code class="break-words">p1 fixed_project 2026-11-01 monthly 20000 EUR 4</code>
            <label :if={@review.order}>Reason<select name="reason" class="select"><option
              value="terms"
              selected
            >
              terms
            </option><option value="attribution">attribution</option><option value="benchmark">
              benchmark
            </option></select></label>
            <button class="btn">Review complete order</button>
          </form>
          <form
            :if={@review.proposal}
            id="order-accept"
            phx-target={@myself}
            phx-submit="accept"
            class="grid gap-2"
          >
            <p>
              {elem(@review.pairs[@review.proposal.opportunity_id], 0) ||
                @review.proposal.opportunity_id} · {@review.proposal.effective_date}
            </p>
            <pre class="whitespace-pre-wrap break-all">{@review.lines}</pre>
            <p
              :for={l <- Jason.decode!(@review.proposal.lines_json)["lines"]}
              :if={l["benchmark_revision"]}
            >
              {l["line_id"]} · annual plan revision {l["benchmark_revision"]} (0 means missing)
            </p>
            <label><input name="confirmed" type="checkbox" value="yes" required />
            I verified this accepted order and all lines against the register.</label>
            <button class="btn btn-primary">{if @review.order,
              do: "Replace all lines",
              else: "Confirm order"}</button>
            <button class="btn" type="button" phx-target={@myself} phx-click="back">Back</button>
          </form>
          <form
            :if={@review.order && "crm.withdraw_booking" in @actions}
            id="order-withdraw"
            phx-target={@myself}
            phx-submit="withdraw"
            class="grid gap-2"
          >
            <label>Withdrawal reason<select name="reason" class="select"><option value="cancelled">
              cancelled
            </option><option value="error">error</option><option value="duplicate">duplicate</option></select></label>
            <label><input name="confirmed" type="checkbox" value="yes" required />
            Permanently withdraw this order and reserve its number.</label>
            <button class="btn">Withdraw order</button>
          </form>
        </div>
      </div>
    </section>
    """
  end
end
