defmodule CrmWeb.BookingPanel do
  @moduledoc "Review a register number and source revisions before accepting a complete replacement."
  use CrmWeb, :live_component
  alias CrmWeb.ContractCall, as: Call
  alias Crm.Bookings
  alias CrmWeb.BookingForm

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

    checked = recheck(socket)

    if a.actor != nil and a.actor == checked.assigns.actor and a.key == checked.assigns.key do
      {:noreply, dispatch(event, params, checked)}
    else
      {:noreply, checked}
    end
  end

  defp dispatch("lookup", %{"booking_id" => id}, socket) do
    Crm.ReadModels.consistent(fn -> lookup(socket, id) end)
  end

  defp dispatch(event, params, %{assigns: %{review: %{form: form, proposal: nil} = r}} = socket)
       when event in ~w(edit review add-line remove-line) do
    if r.action in socket.assigns.actions do
      edit(event, params, socket, r, form)
    else
      error(socket)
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

  defp edit("add-line", _, socket, r, form), do: draft(socket, r, BookingForm.add(form))

  defp edit("remove-line", %{"key" => key}, socket, r, form),
    do: draft(socket, r, BookingForm.remove(form, key))

  defp edit("edit", params, socket, r, form),
    do: draft(socket, r, BookingForm.change(form, params))

  defp edit("review", params, socket, r, form) do
    a = socket.assigns
    form = BookingForm.change(form, params)

    case Crm.ReadModels.consistent(fn -> BookingForm.review(form, r.pairs, a.actor) end) do
      {:ok, raw, pair} ->
        input = %{
          booking_id: r.id,
          company_id: a.company,
          opportunity_id: form.opportunity,
          expected_company_version: pair.company_version,
          expected_opportunity_version: pair.opportunity_version,
          expected_revision: 0,
          effective_date: form.date,
          lines_json: raw
        }

        draft(socket, %{r | proposal: prior(input, r.order, form.reason)}, form)

      {:error, invalid} ->
        draft(socket, r, invalid)
    end
  end

  defp edit(_, _, socket, _, _), do: socket

  defp draft(socket, review, form),
    do: assign(socket, review: %{review | form: form}, notice: nil)

  defp lookup(socket, id) do
    a = socket.assigns

    with true <-
           is_binary(a.company) and Bookings.Terms.id?(id) and "crm.find_booking" in a.actions,
         {:ok, order} <- Call.query(a.actor, "crm.find_booking", %{booking_id: id}),
         true <- is_nil(order) or order.status == :confirmed do
      options = Call.rows(a.actor, "crm.list_opportunities", %{company_id: a.company})

      pairs =
        for o <- options,
            pair = Bookings.pair(%{company_id: a.company, opportunity_id: o.opportunity_id}),
            pair && pair.linked,
            into: %{},
            do: {o.opportunity_id, {o.name, pair}}

      action = if order, do: "crm.correct_booking", else: "crm.confirm_booking"

      review = %{
        id: id,
        order: order,
        action: action,
        pairs: pairs,
        proposal: nil,
        form: BookingForm.new(order)
      }

      assign(socket, review: review, notice: nil, key: Ecto.UUID.generate())
    else
      _ -> error(socket)
    end
  end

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

  defp summary_lines(assigns) do
    ~H"""
    <ul class="space-y-1 break-words">
      <li :for={l <- Jason.decode!(@json)["lines"]}>
        <strong>{l["line_id"]}</strong>
        · {if l["kind"] == "fixed_project", do: "Project", else: "Full-time position"} · {l[
          "starts_on"
        ]} · {CrmWeb.Live.Records.amount(%{amount_micros: l["amount_micros"]})}
        {l["currency_code"]} {l["basis"]} · {if l["months"],
          do: "#{l["months"]} months",
          else: "Indefinite"}
      </li>
    </ul>
    """
  end

  defp field(assigns) do
    assigns =
      assign(assigns,
        id: "order-#{assigns.row_key}-#{assigns.field}",
        name: "lines[#{assigns.row_key}][#{assigns.field}]",
        value: assigns.row[assigns.field],
        error: assigns.errors[assigns.field]
      )

    ~H"""
    <div class="min-w-0">
      <label for={@id}>{@label}</label>
      <select
        :if={@options}
        id={@id}
        name={@name}
        class="select w-full min-w-0"
        aria-invalid={!!@error}
        aria-describedby={@error && @id <> "-error"}
      >
        <option :for={{label, value} <- @options} value={value} selected={value == @value}>
          {label}
        </option>
      </select>
      <input
        :if={!@options}
        id={@id}
        name={@name}
        value={@value}
        type={if @field == "starts_on", do: "date", else: "text"}
        inputmode={%{"rate" => "decimal", "months" => "numeric"}[@field]}
        class="input w-full min-w-0"
        aria-invalid={!!@error}
        aria-describedby={@error && @id <> "-error"}
      />
      <p :if={@error} id={@id <> "-error"} role="alert">{@error}</p>
    </div>
    """
  end

  defp line_fields(assigns) do
    position = assigns.row["kind"] == "ta_position"

    assigns =
      assign(assigns, :fields, [
        {"line_id", "Line ID", nil},
        {"kind", "Kind", [{"Project", "fixed_project"}, {"Full-time position", "ta_position"}]},
        {"starts_on", "Start date", nil},
        position && {"basis", "Rate basis", [{"Monthly", "monthly"}, {"Daily", "daily"}]},
        {"rate", if(position, do: "Rate", else: "Monthly rate"), nil},
        {"currency_code", "Currency",
         [{"Choose currency", ""} | Enum.map(Crm.Reporting.Setting.codes(), &{&1, &1})]},
        position && {"term", "Duration", [{"Fixed", "fixed"}, {"Indefinite", "indefinite"}]},
        (not position or assigns.row["term"] != "indefinite") && {"months", "Months", nil}
      ])

    ~H"""
    <fieldset
      id={"order-line-#{@row_key}"}
      class="min-w-0 space-y-2 rounded border border-line-faint p-2"
    >
      <legend class="px-1 font-semibold">Line {@number}</legend>
      <div class="grid min-w-0 gap-2 [grid-template-columns:repeat(auto-fit,minmax(min(100%,10rem),1fr))]">
        <.field
          :for={{key, label, options} <- @fields}
          row_key={@row_key}
          row={@row}
          errors={@errors}
          field={key}
          label={label}
          options={options}
        />
      </div>
      <button
        :if={@removable}
        type="button"
        class="btn btn-sm"
        phx-target={@target}
        phx-click="remove-line"
        phx-value-key={@row_key}
        aria-label={"Remove line #{@number}"}
      >Remove line</button>
    </fieldset>
    """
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
            <.summary_lines json={@review.order.lines_json} />
            <p :for={pin <- Jason.decode!(@review.order.benchmark_pins_json)}>
              {pin["benchmark_id"]} · {pin["annual_days"] || "Missing"} days · revision {pin[
                "revision"
              ]}
            </p>
          </div>
          <form
            :if={@review.action in @actions and !@review.proposal}
            id="order-review"
            class="grid min-w-0 gap-2"
            phx-target={@myself}
            phx-submit="review"
            phx-change="edit"
            novalidate
          >
            <label>Opportunity<select
              class="select w-full"
              name="opportunity_id"
              required
              aria-invalid={!!@review.form.errors[:opportunity]}
              aria-describedby={@review.form.errors[:opportunity] && "order-opportunity-error"}
            >
              <option value="">Select a linked opportunity</option>
              <option
                :for={{id, {name, _}} <- @review.pairs}
                value={id}
                selected={id == @review.form.opportunity}
              >
                {name || id}
              </option>
            </select></label>
            <p :if={@review.form.errors[:opportunity]} id="order-opportunity-error" role="alert">
              {@review.form.errors.opportunity}
            </p>
            <label>Date confirmed<input
              class="input w-full"
              type="date"
              name="effective_date"
              required
              value={@review.form.date}
              aria-invalid={!!@review.form.errors[:date]}
              aria-describedby={@review.form.errors[:date] && "order-date-error"}
            /></label>
            <p :if={@review.form.errors[:date]} id="order-date-error" role="alert">
              {@review.form.errors.date}
            </p>
            <p>
              Use a unique ID per line. Separate thousands with spaces and decimals with a comma or point (20 000,50). Use up to six decimal places.
            </p>
            <.line_fields
              :for={{{key, row}, number} <- Enum.with_index(@review.form.rows, 1)}
              :key={key}
              row_key={key}
              row={row}
              number={number}
              errors={@review.form.errors[key] || %{}}
              removable={length(@review.form.rows) > 1}
              target={@myself}
            />
            <button
              type="button"
              class="btn"
              phx-target={@myself}
              phx-click="add-line"
              disabled={length(@review.form.rows) >= 100}
            >Add line</button>
            <label :if={@review.order}>Reason<select name="reason" class="select">
              <option
                :for={reason <- ~w(terms attribution benchmark)}
                value={reason}
                selected={reason == @review.form.reason}
              >
                {String.capitalize(reason)}
              </option>
            </select></label>
            <p :if={@review.form.errors[:reason]} role="alert">{@review.form.errors.reason}</p>
            <p :if={@review.form.errors[:order]} role="alert">{@review.form.errors.order}</p>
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
            <.summary_lines json={@review.proposal.lines_json} />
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
