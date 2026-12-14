defmodule CrmWeb.Live.FormulaAdvice do
  @moduledoc "Transient confirmation and proposal bound to one Settings draft and its current sources."
  require Logger
  alias Crm.Metrics.{Drafting, DraftingImpl, Package, Proposal, Review}
  alias CrmWeb.Live.{FormulaEditor, MetricSettings}

  @spec choices(map() | nil) :: map()
  def choices(%{
        formula: %{fields: %{sources: sources}},
        selected: %{definition: %{output_type: :money, key: key}}
      })
      when key not in ~w(abv arr) do
    for {_, %{binding: %{"unit" => unit}} = source} <- sources,
        unit in ["EUR/month", "month"],
        into: %{},
        do: {Ecto.UUID.generate(), source}
  end

  def choices(_), do: %{}

  @spec preview(map(), map(), map(), map()) :: map() | nil
  def preview(session, s, choices, p) do
    key = s.selected.definition.key

    period = p["period"]

    with true <- p["description"] in Proposal.goals() and period in Proposal.periods(key),
         {:ok, bindings} <- bindings(key, period, choices, p) do
      description = p["description"] <> " " <> period

      a = %{
        key: key,
        bindings: bindings,
        token: Ecto.UUID.generate(),
        identity: identity(s),
        body: DraftingImpl.body(Proposal.prompt(description, bindings)),
        phase: :preview
      }

      if current?(session, s, a), do: a
    else
      _ -> nil
    end
  end

  defp bindings(key, _, _, _) when key in ~w(abv arr),
    do: {:ok, Jason.decode!(Package.template(key))["bindings"]}

  defp bindings(_, period, choices, p) do
    with {:ok, rate} <- binding(choices, p["rate"], "EUR/month"),
         {:ok, months} <- binding(choices, p["months"], "month"),
         true <- is_nil(months) or not Proposal.annual?(period) do
      {:ok, Map.reject(%{"rate" => rate, "months" => months}, fn {_, v} -> is_nil(v) end)}
    end
  end

  defp binding(_, "", _), do: {:ok, nil}

  defp binding(choices, token, unit) do
    case choices[token] do
      %{binding: %{"unit" => ^unit} = b} -> {:ok, b}
      _ -> :invalid
    end
  end

  defp identity(s), do: :crypto.hash(:sha256, :erlang.term_to_binary({s.key, s.id, s.formula}))
  @spec current?(map(), map(), map()) :: boolean()
  def current?(session, s, a) do
    with true <- identity(s) == a.identity,
         %{formula: %{fields: %{} = fields}} = fresh <-
           MetricSettings.load(session, %{
             kind: s.kind,
             page: s.page,
             id: s.id,
             version: s.selected.version
           }),
         true <-
           fresh.actor == s.actor and fresh.current == s.current and fresh.selected == s.selected and
             fresh.kind == s.kind,
         true <- fields.sources == s.formula.fields.sources,
         true <-
           Enum.all?(a.bindings, fn {_, b} ->
             b["synthetic"] == true or
               Enum.any?(fields.sources, fn {_, source} -> source.binding == b end)
           end),
         {:ok, _} <- review(s, Package.template(a.key)) do
      true
    else
      _ -> false
    end
  end

  @spec request(map(), map(), map()) :: {:ok, binary()} | :unavailable
  def request(session, s, a) do
    id = Ecto.UUID.generate()
    result = fetch(session, s, a)
    status = if result == :unavailable, do: "unavailable", else: "received"
    Logger.info("Formula drafting status=#{status} request_id=#{id}")
    result
  end

  defp fetch(session, s, a) do
    Drafting.current().suggest(a.body, fn ->
      current?(session, s, a) and System.monotonic_time(:millisecond) < a.deadline
    end)
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end

  @spec receive_reply(map(), map(), map(), binary()) :: map() | nil
  def receive_reply(session, s, a, reply) do
    with true <- current?(session, s, a),
         {:ok, bytes, q} <- Proposal.build(reply, a),
         {:ok, %{results: [sample | required]}} <- review(s, bytes),
         true <- Enum.all?(required, & &1.pass),
         f = FormulaEditor.open(bytes, s.actor, s.kind),
         true <- f.sources == s.formula.fields.sources do
      inputs = hd(f.cases)["inputs"]
      f = prepare_cases(f, required)

      Map.merge(a, %{
        phase: :proposal,
        example_inputs: inputs,
        display: if(required != [], do: sample.display),
        error: nil,
        fields: f,
        question: q,
        token: Ecto.UUID.generate()
      })
    else
      _ -> nil
    end
  end

  defp prepare_cases(f, []) do
    blank = Map.put(hd(f.cases), "expected", "")
    %{f | cases: [blank], trial: blank}
  end

  defp prepare_cases(f, _) do
    [_sample | mandatory] = f.cases
    %{f | cases: mandatory, trial: hd(mandatory)}
  end

  @spec submit(map(), map(), map(), map()) :: {:proposal, map()} | {:copy, map()} | nil
  def submit(session, s, a, attrs) do
    with true <- current?(session, s, a),
         true <- is_map(attrs) and Map.keys(attrs) -- ~w(nodes cases) == [],
         true <-
           Enum.all?(Map.get(attrs, "nodes", %{}), fn {path, edit} ->
             match?(%{"choice" => "constant"}, a.fields.nodes[path]) and
               Map.keys(edit) == ["value"]
           end),
         true <-
           Enum.all?(attrs["cases"], fn {_, c} ->
             Map.keys(c) -- ~w(date expected inputs) == [] and
               Map.keys(Map.get(c, "inputs", %{})) -- Map.keys(a.bindings) == []
           end),
         f = FormulaEditor.change(a.fields, attrs),
         true <- FormulaEditor.bindings(f) == a.bindings do
      evaluate(s, a, f)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  catch
    :invalid -> nil
  end

  defp evaluate(s, %{key: key} = a, f) when key not in ~w(abv arr) do
    expected = hd(f.cases)["expected"]

    if FormulaEditor.valid_amount?(f.unit, expected) do
      compare(a, f, local_review(s, f))
    else
      retry(a, f, "Enter your expected EUR amount using digits and up to six decimal places.")
    end
  end

  defp evaluate(s, _, f), do: copy(s, f)

  defp local_review(s, f) do
    review(s, FormulaEditor.encode(f, false))
  catch
    :invalid -> :invalid
  end

  defp compare(a, f, {:ok, %{passed: true, results: [result]}}) do
    {:proposal,
     %{
       a
       | phase: :checked,
         fields: f,
         token: Ecto.UUID.generate(),
         display: result.display,
         error: nil
     }}
  end

  defp compare(a, f, {:ok, %{results: [result]}}) do
    expected = FormulaEditor.display(f.unit, result.expected)

    retry(
      a,
      f,
      "You expected #{expected}. The rule calculated #{result.display} locally. Check the inputs, constants or expected amount and try again."
    )
  end

  defp compare(a, f, :invalid),
    do: retry(a, f, "Check the date, constants and synthetic inputs, then try again.")

  defp compare(_, _, _), do: nil

  defp retry(a, f, error),
    do: {:proposal, %{a | fields: f, error: error, token: Ecto.UUID.generate()}}

  @spec copy_checked(map(), map(), map()) :: {:copy, map()} | nil
  def copy_checked(session, s, %{phase: :checked} = a) do
    if current?(session, s, a), do: copy(s, a.fields)
  end

  defp copy(s, f) do
    with {:ok, %{passed: true}} <-
           review(s, FormulaEditor.encode(f, false)) do
      formula = %{s.formula | fields: f, preview: nil, trial: nil} |> Map.delete(:bytes)
      {:copy, %{s | formula: formula, key: Ecto.UUID.generate()}}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  catch
    :invalid -> nil
  end

  defp review(s, bytes),
    do: Review.preview(s.actor, s.id, s.selected.version, s.current.revision, bytes)
end
