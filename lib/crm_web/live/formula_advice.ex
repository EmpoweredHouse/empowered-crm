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

    with {term, _} <-
           Enum.find(Proposal.rules(key), fn {_, label} -> label == p["description"] end),
         {:ok, bindings} <- bindings(key, term, choices, p) do
      a = %{
        key: key,
        term: term,
        bindings: bindings,
        token: Ecto.UUID.generate(),
        identity: identity(s),
        body: DraftingImpl.body(Proposal.prompt(term, bindings)),
        phase: :preview
      }

      if current?(session, s, a), do: a
    else
      _ -> nil
    end
  end

  defp bindings(key, _, _, _) when key in ~w(abv arr),
    do: {:ok, Jason.decode!(Package.template(key))["bindings"]}

  defp bindings(_, term, choices, p) do
    with {:ok, rate} <- binding(choices, p["rate"], "EUR/month"),
         {:ok, months} <- binding(choices, p["months"], "month"),
         true <- is_nil(months) or term == "months" do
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
         {:ok, %{passed: true}} <- review(s, bytes),
         f = FormulaEditor.open(bytes, s.actor, s.kind),
         true <- f.sources == s.formula.fields.sources do
      Map.merge(a, %{phase: :proposal, fields: f, question: q, token: Ecto.UUID.generate()})
    else
      _ -> nil
    end
  end

  @spec copy(map(), map(), map(), map()) :: map() | nil
  def copy(session, s, a, attrs) do
    with true <- current?(session, s, a),
         true <- is_map(attrs) and Map.keys(attrs) -- ~w(nodes cases) == [],
         true <-
           Enum.all?(Map.get(attrs, "nodes", %{}), fn {path, edit} ->
             match?(%{"choice" => "constant"}, a.fields.nodes[path]) and
               Map.keys(edit) == ["value"]
           end),
         f = FormulaEditor.change(a.fields, attrs),
         true <- FormulaEditor.bindings(f) == a.bindings,
         {:ok, %{passed: true}} <- review(s, FormulaEditor.encode(f, false)) do
      formula = %{s.formula | fields: f, preview: nil, trial: nil} |> Map.delete(:bytes)
      %{s | formula: formula, key: Ecto.UUID.generate()}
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
