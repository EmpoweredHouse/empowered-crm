defmodule CrmWeb.BookingForm do
  @moduledoc "Editable register rows and conversion to exact, reviewed order terms."
  alias Crm.Bookings.Terms
  alias CrmWeb.Live.Records
  alias CrmWeb.ContractCall

  @blank %{
    "line_id" => "",
    "kind" => "fixed_project",
    "starts_on" => "",
    "rate" => "",
    "currency_code" => "",
    "months" => "",
    "term" => "fixed",
    "basis" => "monthly"
  }

  @ambiguous ~r/\A[0-9]{1,3}[,.][0-9]{3}\z/

  @spec display_rate(integer()) :: binary()
  def display_rate(micros) do
    value = Records.amount(%{amount_micros: micros})
    if Regex.match?(@ambiguous, value), do: value <> "0", else: value
  end

  @spec new(map() | nil) :: map()
  def new(order) do
    rows =
      if order, do: Enum.map(Jason.decode!(order.lines_json)["lines"], &edit/1), else: [@blank]

    %{
      rows: Enum.with_index(rows, fn row, i -> {Integer.to_string(i), row} end),
      next: length(rows),
      errors: %{},
      opportunity: order && order.opportunity_id,
      date: order && Date.to_iso8601(order.effective_date),
      reason: "terms"
    }
  end

  defp edit(line) do
    line
    |> Map.take(Map.keys(@blank))
    |> Map.put("rate", display_rate(line["amount_micros"]))
    |> Map.put("months", to_string(line["months"]))
  end

  @spec change(map(), map()) :: map()
  def change(form, params) do
    lines = as_map(params["lines"])

    rows =
      for {key, row} <- form.rows do
        input = as_map(lines[key])

        fields =
          for {name, value} <- input,
              is_map_key(@blank, name),
              is_binary(value),
              into: %{},
              do: {name, value}

        {key, Map.merge(row, fields)}
      end

    updated = %{
      form
      | rows: rows,
        opportunity: text(params["opportunity_id"]),
        date: text(params["effective_date"]),
        reason: text(params["reason"] || "terms"),
        errors: %{}
    }

    if form.errors == %{}, do: updated, else: %{updated | errors: elem(validate_rows(rows), 1)}
  end

  defp as_map(value) when is_map(value), do: value
  defp as_map(_), do: %{}
  defp text(value) when is_binary(value), do: value
  defp text(_), do: ""

  @spec add(map()) :: map()
  def add(%{rows: rows, next: n} = form) when length(rows) < 100,
    do: %{form | rows: rows ++ [{to_string(n), @blank}], next: n + 1}

  def add(form), do: form

  @spec remove(map(), binary()) :: map()
  def remove(%{rows: [_, _ | _]} = form, key),
    do: %{form | rows: List.keydelete(form.rows, key, 0), errors: Map.delete(form.errors, key)}

  def remove(form, _), do: form

  @spec review(map(), map(), struct()) :: {:ok, binary(), map()} | {:error, map()}
  def review(form, pairs, actor) do
    {results, errors} = validate_rows(form.rows)

    errors =
      errors
      |> check(
        :opportunity,
        Map.has_key?(pairs, form.opportunity),
        "Choose a linked opportunity."
      )
      |> check(:date, confirmed?(form.date), "Enter a confirmation date no later than today.")
      |> check(
        :reason,
        form.reason in ~w(terms attribution benchmark),
        "Choose a correction reason."
      )

    if errors == %{} do
      encode(form, actor, for({_, {:ok, line}} <- results, do: line), pairs[form.opportunity])
    else
      {:error, %{form | errors: errors}}
    end
  end

  defp validate_rows(rows) do
    counts = Enum.frequencies_by(rows, fn {_, row} -> row["line_id"] end)
    results = for {key, row} <- rows, do: {key, validate(row, counts)}
    errors = for {key, {:error, issues}} <- results, into: %{}, do: {key, issues}

    {results, errors}
  end

  defp confirmed?(date) when is_binary(date) do
    with {:ok, day} <- Date.from_iso8601(date),
         do: not Date.after?(day, DateTime.to_date(EhosContract.Clock.now())),
         else: (_ -> false)
  end

  defp confirmed?(_), do: false

  defp check(errors, _, true, _), do: errors
  defp check(errors, key, false, message), do: Map.put(errors, key, message)

  defp validate(row, counts) do
    id = row["line_id"]
    position = row["kind"] == "ta_position"
    basis = if position, do: row["basis"], else: "monthly"
    term = if position, do: row["term"], else: "fixed"
    code = String.upcase(row["currency_code"])
    amount = rate(row["rate"])

    months =
      if Regex.match?(~r/\A[0-9]{1,4}\z/, row["months"]), do: String.to_integer(row["months"])

    errors =
      %{}
      |> check("line_id", counts[id] == 1, "Use a different ID for each line.")
      |> check("line_id", Terms.id?(id), "Use 1–64 lowercase letters, digits or hyphens.")
      |> check(
        "kind",
        row["kind"] in ~w(fixed_project ta_position),
        "Select a project or position."
      )
      |> check(
        "starts_on",
        match?({:ok, _}, Date.from_iso8601(row["starts_on"])),
        "Enter a valid start date."
      )
      |> check(
        "rate",
        is_integer(amount),
        rate_error(amount)
      )
      |> check(
        "currency_code",
        code in Crm.Reporting.Setting.codes(),
        "Choose a supported currency."
      )
      |> check("basis", basis in ~w(monthly daily), "Choose daily or monthly.")
      |> check("term", term in ~w(fixed indefinite), "Choose a fixed or indefinite term.")
      |> check("months", term == "indefinite" or months in 0..1200, "Enter 0–1200 whole months.")

    if errors == %{} do
      line = %{
        line_id: id,
        kind: row["kind"],
        starts_on: row["starts_on"],
        amount_micros: amount,
        currency_code: code,
        basis: basis,
        term: term
      }

      {:ok, if(term == "fixed", do: Map.put(line, :months, months), else: line)}
    else
      {:error, errors}
    end
  end

  defp rate_error({:ambiguous, value}) do
    grouped = String.replace(value, [",", "."], " ")
    "Use #{grouped} for thousands or #{value}0 for a decimal rate."
  end

  defp rate_error(_), do: "Enter a nonnegative rate with up to six decimals, e.g. 20 000,50."

  defp rate(text) do
    value = String.trim(text)

    if Regex.match?(@ambiguous, value), do: {:ambiguous, value}, else: parse_rate(value)
  end

  defp parse_rate(value) do
    with true <-
           Regex.match?(
             ~r/\A(?:[0-9]{1,13}|[0-9]{1,3}(?:[ \x{00a0}\x{202f}][0-9]{3}){1,4})(?:[,.][0-9]{1,6})?\z/u,
             value
           ),
         normalized =
           value |> String.replace(~r/[ \x{00a0}\x{202f}]/u, "") |> String.replace(",", "."),
         [whole, fraction | _] = String.split(normalized <> ".", "."),
         digits = String.pad_trailing(fraction, 6, "0"),
         n when n <= 9_223_372_036_854_775_807 <- String.to_integer(whole <> digits),
         do: n,
         else: (_ -> nil)
  end

  defp encode(form, actor, lines, {_, pair}) do
    years = for %{basis: "daily"} = l <- lines, uniq: true, do: String.slice(l.starts_on, 0, 4)
    plans = Map.new(years, &{&1, revision(actor, &1)})
    pinned = Enum.map(lines, &pin(&1, plans))
    raw = Jason.encode!(%{format: 1, lines: pinned})

    case Terms.parse(raw) do
      {:ok, _} ->
        {:ok, raw, pair}

      _ ->
        {:error,
         %{
           form
           | errors: %{
               order: "Cannot verify order terms or annual plans. Review the lines and try again."
             }
         }}
    end
  end

  defp revision(actor, year) do
    case ContractCall.query(actor, "crm.find_booking_day_benchmark", %{benchmark_id: year}) do
      {:ok, nil} -> 0
      {:ok, plan} -> plan.revision
      _ -> nil
    end
  end

  defp pin(%{basis: "daily"} = line, plans),
    do: Map.put(line, :benchmark_revision, plans[String.slice(line.starts_on, 0, 4)])

  defp pin(line, _), do: line
end
