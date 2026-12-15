defmodule Crm.Explanations do
  @moduledoc "One authorized cut per query. Replay recomputes all evidence before returning even one page."
  alias Crm.Explanations.{Access, History, Reference}
  @spec read(struct(), binary(), struct(), module(), module()) :: struct() | nil
  def read(actor, name, params, provider, row) do
    p = Map.merge(%{view_id: nil, cursor: nil}, Map.from_struct(params))
    p = %{p | surface: to_string(p.surface)}

    with true <- Access.allowed?(actor, name, p),
         true <- is_nil(p.cursor) or is_binary(p.reference) do
      Crm.ReadModels.consistent(fn -> resolve(actor, name, p, provider, row) end)
    else
      _ -> nil
    end
  end

  defp resolve(actor, name, p, provider, row) do
    high = History.position()
    %{} = r = Reference.runtime()
    id = provider.metric(p)
    {:ok, view} = Access.view(actor, p, id)
    scope = {actor.subject, name, Map.drop(p, [:cursor, :reference]), id, view}
    {pos, time, warnings, expected} = cut(r, scope, p.reference, high)
    expiry = DateTime.shift(time, month: 12)
    true = DateTime.compare(r.now, time) != :lt and DateTime.before?(r.now, expiry)
    current = History.metric(id, high, r.now, p)
    original = if expected, do: History.metric(id, pos, time, p), else: current

    {fields, items, proof, flags} =
      provider.build(actor, p, current, original, pos, high, warnings)

    data = Map.merge(original.fields, fields)
    digest = Reference.digest({History.anchor(pos), data, items, proof, flags})
    true = is_nil(expected) or digest == expected
    ref = p.reference || Reference.seal(r, scope, [pos, DateTime.to_iso8601(time), flags, digest])
    output = page(data, items, p.cursor, ref, r)
    struct!(row, Map.merge(output, %{reference: ref, expires_at: expiry}))
  rescue
    _ in [
      MatchError,
      ArgumentError,
      KeyError,
      FunctionClauseError,
      Enum.OutOfBoundsError,
      Jason.DecodeError,
      EhosContract.NewerSchemaError,
      Ecto.NoResultsError,
      Ecto.MultipleResultsError,
      BadMapError,
      BadBooleanError
    ] ->
      nil
  catch
    :unavailable -> nil
    :invalid -> nil
  end

  defp cut(r, _, nil, high), do: {high, r.now, nil, nil}

  defp cut(r, scope, ref, high) do
    [pos, iso, flags, digest] = Reference.open(r, scope, ref)
    true = pos <= high
    {:ok, time, 0} = DateTime.from_iso8601(iso)
    {pos, time, flags, digest}
  end

  defp page(data, nil, nil, _, _), do: data

  defp page(data, items, cursor, ref, r) do
    scope = {:cursor, ref}
    rest = after_cursor(items, cursor, scope, r)
    {lines, more} = Enum.split(rest, 100)
    next = if more != [], do: Reference.seal(r, scope, key(List.last(lines)))
    Map.merge(data, %{lines_json: Jason.encode!(%{format: 1, lines: lines}), next_cursor: next})
  end

  defp after_cursor(items, nil, _, _), do: items

  defp after_cursor(items, cursor, scope, r) do
    last = Reference.open(r, scope, cursor)
    [_ | tail] = Enum.drop_while(items, &(key(&1) != last))
    tail
  end

  defp key(line), do: [line.booking_id, line.revision, line.line_id]
end

defmodule Crm.Bookings.ExplainAbv do
  @moduledoc false
  use Crm.Contracts.Bookings, query: :explain_company_abv
  @impl true
  def explain_company_abv(p, %{actor: actor}),
    do: Crm.Explanations.read(actor, "crm.explain_company_abv", p, Crm.Explanations.Orders, Row)
end

defmodule Crm.Companies.ExplainMetric do
  @moduledoc false
  use Crm.Contracts.Companies, query: :explain_company_metric
  @impl true
  def explain_company_metric(p, %{actor: actor}),
    do:
      Crm.Explanations.read(
        actor,
        "crm.explain_company_metric",
        p,
        Crm.Explanations.Calculation,
        Row
      )
end

defmodule Crm.Opportunities.ExplainMetric do
  @moduledoc false
  use Crm.Contracts.Opportunities, query: :explain_opportunity_metric
  @impl true
  def explain_opportunity_metric(p, %{actor: actor}),
    do:
      Crm.Explanations.read(
        actor,
        "crm.explain_opportunity_metric",
        p,
        Crm.Explanations.Calculation,
        Row
      )
end
