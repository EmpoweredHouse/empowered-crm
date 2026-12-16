defmodule CrmWeb.Live.MetricSettings do
  @moduledoc "Recheck the signed-in actor, record access and editor revision on each submission."
  alias Crm.Metrics
  alias CrmWeb.Live.FormulaEditor
  alias Crm.Metrics.{Package, Review}
  alias CrmWeb.ContractCall, as: Call
  alias Crm.Contracts.OrganizationMetrics.ReadModels.Metrics.Row

  @actions ~w(define_metric revise_metric activate_manual_metric set_metric_enabled restore_metric_version save_metric_formula activate_metric_formula)

  def load(session, opts) do
    with {:ok, actor} <- Call.actor(session),
         true <-
           Metrics.admin?(actor) and Metrics.permits?(actor, "crm.list_metrics") and
             Metrics.permits?(actor, "crm.find_metric"),
         kinds = Enum.filter([:company, :opportunity], &Crm.CustomFields.reads?(actor, &1)),
         [first | _] <- kinds do
      kind = if opts[:kind] in kinds, do: opts.kind, else: first
      page = opts[:page] || 1
      rows = Metrics.list(actor, %{record_kind: kind, page: page, page_size: 10}, Row, true)
      current = Enum.find(rows, &(&1.metric_id == opts[:id]))
      version = if current, do: opts[:version] || current.version

      selected =
        if current,
          do:
            Call.row(actor, "crm.find_metric", %{metric_id: current.metric_id, version: version})

      active =
        if current && current.active_version,
          do:
            Call.row(actor, "crm.find_metric", %{
              metric_id: current.metric_id,
              version: current.active_version
            })

      dependency =
        if current && Metrics.permits?(actor, "crm.metric_dependencies"),
          do: Call.row(actor, "crm.metric_dependencies", %{metric_id: current.metric_id})

      actions = Enum.filter(@actions, &Metrics.permits?(actor, "crm." <> &1, :command))

      if is_nil(current) or (selected != nil and (current.active_version == nil or active != nil)) do
        %{
          actor: actor,
          kinds: kinds,
          kind: kind,
          page: page,
          rows: rows,
          current: current,
          selected: selected,
          formula: editor(actor, current, selected, actions),
          active: active,
          dependency: dependency,
          actions: actions,
          id: if(current, do: current.metric_id, else: Ecto.UUID.generate()),
          key: Ecto.UUID.generate()
        }
      end
    else
      _ -> nil
    end
  end

  defp editor(actor, m, %{definition: %{mode: :formula}} = v, actions) do
    saved = lookup(actor, m.metric_id, v.version)
    draft = m.version == v.version and m.active_version != v.version

    cond do
      saved ->
        previous = if draft && m.active_version, do: lookup(actor, m.metric_id, m.active_version)

        %{
          saved: saved,
          preview: Review.saved_preview(actor, m.metric_id, v.version),
          fields: nil,
          review: FormulaEditor.open(saved.formula_json, actor, v.definition.record_kind),
          previous:
            if(previous,
              do: FormulaEditor.open(previous.formula_json, actor, v.definition.record_kind)
            ),
          trial: nil,
          activate:
            draft and saved.validation_status == "passing" and v.definition.key not in ~w(abv arr) and
              "activate_metric_formula" in actions
        }

      draft and "save_metric_formula" in actions ->
        source = v.source_version || if(v.version > 1, do: v.version - 1)
        prior = if source, do: lookup(actor, m.metric_id, source)

        bytes =
          if prior,
            do: prior.formula_json,
            else: Package.template(v.definition.key, v.definition.output_type)

        %{
          saved: nil,
          preview: nil,
          fields: FormulaEditor.open(bytes, actor, v.definition.record_kind),
          trial: nil,
          activate: false
        }

      true ->
        nil
    end
  end

  defp editor(_, _, _, _), do: nil

  defp lookup(actor, id, v) do
    if Metrics.permits?(actor, "crm.find_metric_formula"),
      do: Call.row(actor, "crm.find_metric_formula", %{metric_id: id, version: v})
  end

  def edit(%{formula: %{fields: %{} = fields}} = s, action, attrs) do
    updated =
      case action do
        "change" ->
          FormulaEditor.change(fields, attrs)

        "daily" when s.selected.definition.key == "abv" ->
          FormulaEditor.open(Package.day_template(), s.actor, s.kind)

        "monthly" when s.selected.definition.key == "abv" ->
          FormulaEditor.open(Package.template("abv"), s.actor, s.kind)

        _ ->
          FormulaEditor.edit(fields, action)
      end

    draft(s, updated, nil)
  rescue
    _ in [ArgumentError, BadMapError, FunctionClauseError] -> draft(s, fields, :invalid)
  catch
    :invalid -> draft(s, fields, :invalid)
  end

  defp draft(s, fields, result) do
    %{
      s
      | formula: %{s.formula | preview: result, fields: fields, trial: nil} |> Map.delete(:bytes)
    }
  end

  def preview(s, trial?) do
    bytes = FormulaEditor.encode(s.formula.fields, trial?)
    result = Review.preview(s.actor, s.id, s.current.version, s.current.revision, bytes)

    case result do
      :unavailable ->
        :refresh

      {:ok, %{results: [r]}} when trial? ->
        fields =
          put_in(
            s.formula.fields,
            [:trial, "expected"],
            FormulaEditor.decimal(s.formula.fields.unit, r.actual)
          )

        %{s | formula: %{s.formula | fields: fields, trial: r.actual, preview: nil}}

      _ ->
        %{s | formula: %{s.formula | preview: result} |> Map.put(:bytes, bytes)}
    end
  catch
    :invalid -> draft(s, s.formula.fields, :invalid)
  end

  def submit(session, s, action, attrs) do
    with {:ok, actor} when actor == s.actor <- Call.actor(session),
         true <- action in s.actions,
         %{} = fresh <-
           load(session, %{
             kind: s.kind,
             page: s.page,
             id: s.id,
             version: s.selected && s.selected.version
           }),
         true <-
           fresh.current == s.current and fresh.selected == s.selected and fresh.kind == s.kind,
         {:ok, params} <- input(s, action, attrs),
         {:ok, %{events: [event]}} <- Call.command(actor, "crm." <> action, params, s.key),
         true <-
           event.metric_id == s.id and
             event.revision == Map.get(params, :expected_revision, 0) + 1,
         {:ok, ^actor} <- Call.actor(session) do
      {:ok, load(session, %{kind: s.kind, page: s.page, id: s.id})}
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Refresh and check the current revision and your access."}
    end
  end

  defp input(%{formula: %{bytes: bytes, preview: {:ok, _}}} = s, "save_metric_formula", _) do
    {:ok, Map.merge(base(s), %{version: s.current.version, formula_json: bytes})}
  end

  defp input(%{formula: %{activate: true, saved: f}} = s, "activate_metric_formula", %{
         "confirmed" => "true",
         "effective_date" => date,
         "review_digest" => digest
       })
       when digest == f.review_digest and is_binary(date) and date != "" do
    {:ok,
     Map.merge(base(s), %{
       confirmed: true,
       effective_date: date,
       version: f.version,
       review_digest: digest
     })}
  end

  defp input(s, action, attrs) when action in ~w(define_metric revise_metric) do
    new = action == "define_metric"

    with true <- new == is_nil(s.current),
         true <- new or s.current.version == s.selected.version,
         %{
           "name" => name,
           "meaning" => meaning,
           "abbreviation" => abbr,
           "aggregation" => aggregation
         } <- attrs do
      identity =
        if new,
          do: %{
            key: attrs["key"],
            mode: attrs["mode"],
            output_type: attrs["output_type"],
            record_kind: s.kind
          },
          else: Map.take(s.current.definition, [:key, :mode, :output_type, :record_kind])

      d =
        Map.merge(identity, %{
          name: name,
          meaning: meaning,
          abbreviation: abbr,
          aggregation: aggregation,
          read_scope: "explicit_grants",
          surfaces: Enum.filter(~w(table detail), &(attrs[&1] == "true"))
        })

      {:ok, Map.put(if(new, do: %{metric_id: s.id}, else: base(s)), :definition, d)}
    else
      _ -> :invalid
    end
  end

  defp input(%{current: %{} = m} = s, "activate_manual_metric", %{
         "confirmed" => "true",
         "effective_date" => date
       }) do
    {:ok, Map.merge(base(s), %{confirmed: true, version: m.version, effective_date: date})}
  end

  defp input(%{current: %{} = m} = s, "set_metric_enabled", _),
    do: {:ok, Map.put(base(s), :enabled, not m.enabled)}

  defp input(%{selected: %{} = v} = s, "restore_metric_version", _),
    do: {:ok, Map.put(base(s), :source_version, v.version)}

  defp input(_, _, _), do: :invalid
  defp base(s), do: %{metric_id: s.id, expected_revision: s.current.revision}
end
