defmodule DeclarationModel do
  @moduledoc "Read only CRM declaration syntax before compiling, then export the engine's model."
  @dsl ~w(actor actor_is aggregate answers cancels command constraint consumes context correlate
    effect ended ends_on entity event expect external field given identity initial invariant issues
    lifecycle on operation param policy process_manager query read_model record rejected relation
    scenario sets starts_on state status subdomain subject target term timer transition value)a

  def guard_source(path) do
    {:defmodule, _, [{:__aliases__, _, module}, [do: body]]} =
      Code.string_to_quoted!(File.read!(path))

    kind = kind(String.replace_prefix(path, "patch/", ""), module)
    {:__block__, _, forms} = body
    {uses, rest} = Enum.split_with(forms, &match?({:use, _, _}, &1))
    [{:use, _, [{:__aliases__, _, [:EhosContract, ^kind]}, options]}] = uses
    Macro.prewalk(options, &allowed/1)
    Enum.each(rest, &guard_form(kind, &1))
    module
  end

  defp kind("lib/crm/domain.ex", [:Crm, :Domain]), do: :Domain

  defp kind("lib/crm/contracts/" <> file, [:Crm, :Contracts, name]) do
    true = file == Macro.underscore(Atom.to_string(name)) <> ".ex"
    :Contract
  end

  # Only direct scenario steps get data syntax. Walk every other subtree unchanged.
  defp guard_form(:Contract, {:scenario, meta, [title, options, [do: body]]}) do
    Macro.prewalk(options, &allowed/1)
    guard_form(:Contract, {:scenario, meta, [title, [do: body]]})
  end

  defp guard_form(:Contract, {:scenario, _, [title, [do: body]]}) do
    Macro.prewalk(title, &allowed/1)

    steps =
      case body do
        {:__block__, _, forms} -> forms
        step -> [step]
      end

    Enum.each(steps, &guard_step/1)
  end

  defp guard_form(_, form), do: Macro.prewalk(form, &allowed/1)

  defp guard_step({step, _, [name, {:%{}, _, _} = data]})
       when step in [:given, :command, :expect, :query, :on, :record, :issues] and is_atom(name),
       do: guard_data(data)

  defp guard_step({step, _, [{:%{}, _, _} = data]}) when step in [:state, :answers],
    do: guard_data(data)

  defp guard_step({:answers, _, [rows]}) when is_list(rows), do: guard_data(rows)
  defp guard_step(step), do: Macro.prewalk(step, &allowed/1)

  defp guard_data({:-, _, [n]}) when is_integer(n) and n in 1..9_223_372_036_854_775_808, do: :ok

  defp guard_data({:%{}, _, entries}) do
    Enum.each(entries, fn
      {key, value} ->
        Macro.prewalk(key, &allowed/1)
        guard_data(value)

      other ->
        Macro.prewalk(other, &allowed/1)
    end)
  end

  defp guard_data(items) when is_list(items), do: Enum.each(items, &guard_data/1)
  defp guard_data(other), do: Macro.prewalk(other, &allowed/1)

  defp allowed({:@, _, [{name, _, _}]} = node) when name in [:moduledoc, :steps], do: node

  defp allowed({name, _, _} = node)
       when name in @dsl or
              name in [:__block__, :__aliases__, :%{}, :<>, :<<>>, :sigil_s, :moduledoc, :steps],
       do: node

  defp allowed({_, _, _}), do: raise("non-declaration expression")
  defp allowed(node), do: node

  def export(destination, isolated, inputs \\ %{}, phase \\ nil) do
    models =
      for mod <- Mix.Tasks.Compile.EhosContract.modules(Mix.Project.compile_path()),
          Code.ensure_loaded!(mod),
          isolated or function_exported?(mod, :__ehos_contract_model__, 0) do
        false = function_exported?(mod, :__ehos_implementation__, 0)
        EhosContract.Model.fetch(mod)
      end

    contracts = Enum.filter(models, &(&1.kind == :contract))
    true = length(contracts) == length(Path.wildcard("lib/crm/contracts/*.ex"))
    domain = EhosContract.Model.fetch(Crm.Domain)

    for model <- contracts,
        query <- model.queries,
        params = inputs[Atom.to_string(query.name)],
        params do
      values = EhosContract.Codec.values(model.domain)
      {:ok, _} = EhosContract.Codec.decode(query.params, params, values, strings: true)
    end

    commands = for m <- contracts, c <- m.commands, do: [m.id, c.unit, c.name, digest(c)]

    invariants =
      for m <- contracts, u <- m.units, i <- u.invariants, do: [m.id, u.name, i.name, digest(i)]

    scenarios =
      for m <- contracts,
          s <- m.scenarios,
          s.trigger.kind == :command,
          do: [m.id, s.target.name, s.trigger.name, s.description, s.rejected, s.expect != []]

    result = %{
      queries:
        Enum.sort(
          for m <- contracts, q <- m.queries do
            [q.name, Enum.sort(for p <- q.params, not p.optional, do: p.name)]
          end
        ),
      compiled: Enum.sort(for m <- models, do: [m.module, digest(m)]),
      facts: models |> Enum.flat_map(&facts/1) |> Enum.sort(),
      versions: Enum.sort(for m <- models, do: [m.module, m.version]),
      commands: Enum.sort(commands),
      invariants: Enum.sort(invariants),
      values:
        digest(
          Enum.map(domain.values, &{&1.name, &1.invariants})
          |> Enum.reject(&(elem(&1, 1) == []))
        ),
      scenarios: Enum.sort(scenarios)
    }

    File.write!(destination, Jason.encode!(review(result, models, phase)))
  end

  defp review(result, _, nil), do: result
  defp review(result, models, phase), do: Map.put(result, :taskReview, task_review(models, phase))

  # Remove only the reviewed additions. The remainder includes grants, lifecycle,
  # existing field order, rejection rules and the complete original scenarios.
  @spec task_review([map()], String.t()) :: map()
  def task_review(models, phase) do
    {tasks, others} = Enum.split_with(models, &(&1.module == Crm.Contracts.Tasks))
    [task] = tasks
    {normalized, additions} = task_model(task, phase)
    stable = Map.drop(normalized, [:version, :digests, :text_digest, :text_digests])
    frozen = digest({stable, Enum.sort(others)})
    %{frozen: frozen, additions: additions}
  end

  defp task_model(task, "before"), do: {task, []}

  defp task_model(task, "after") do
    {added, prior} =
      Enum.split_with(task.scenarios, fn s ->
        s.trigger.kind == :command and s.trigger.name in [:create_task, :edit_task] and
          Map.has_key?(s.trigger.data, :due_kind)
      end)

    [unit] = task.units
    {[rule], invariants} = Enum.split_with(unit.invariants, &(&1.name == :valid_task_deadline))
    true = String.trim(rule.label) != ""

    normalized = %{
      task
      | scenarios: prior,
        units: [%{unit | invariants: invariants}],
        commands: Enum.map(task.commands, &original_command/1),
        events: Enum.map(task.events, &original_fields(&1, [:created, :edited])),
        read_models: Enum.map(task.read_models, &original_fields(&1, [:tasks]))
    }

    {normalized, Enum.map(added, &task_case/1)}
  end

  defp original_command(%{name: name} = command) when name in [:create_task, :edit_task] do
    {[:valid_task_deadline], prior} =
      Enum.split_with(command.rejects, &(&1 == :valid_task_deadline))

    original_fields(%{command | rejects: prior}, [name])
  end

  defp original_command(command), do: command

  defp original_fields(item, names) do
    if item.name in names do
      {[field], prior} = Enum.split_with(item.fields, &(&1.name == :due_kind))

      expected = %{
        Enum.find(prior, &(&1.name == :due_at))
        | name: :due_kind,
          type: {:enum, [:calendar_day, :instant]}
      }

      true = field == expected
      %{item | fields: prior}
    else
      item
    end
  end

  defp task_case(s) do
    %{name: :task, kind: :aggregate} = s.target
    %{name: command, data: data} = s.trigger
    true = s.actor in [nil, :member]
    true = data.due_kind in [:calendar_day, :instant]

    case s.rejected do
      nil ->
        [%{event: event, data: expected}] = s.expect
        true = event == %{create_task: :created, edit_task: :edited}[command]
        true = expected.due_kind == data.due_kind and expected.due_at == data.due_at
        {:ok, _, _} = DateTime.from_iso8601(data.due_at)
        false = invalid_deadline?(data)

      :valid_task_deadline ->
        [] = s.expect
        true = invalid_deadline?(data)
    end

    [command, s.description, s.rejected, s.expect != []]
  end

  defp invalid_deadline?(%{due_at: time, due_kind: :calendar_day}) when is_binary(time) do
    {:ok, instant, _} = DateTime.from_iso8601(time)
    Time.compare(DateTime.to_time(instant), Time.new!(0, 0, 0)) != :eq
  end

  defp invalid_deadline?(data), do: is_nil(Map.get(data, :due_at))

  # Whole-model hashes bind the exact build. Separate declarations let a later
  # review extend a unit without replacing its existing rules or scenarios.
  defp facts(model) do
    model
    |> Map.drop([:version, :digests, :text_digest, :text_digests, :grants])
    |> Enum.flat_map(fn {key, value} ->
      for item <- List.wrap(value) do
        digest({model.module, key, declaration(key, item)})
      end
    end)
  end

  # Invariants are compared separately, scoped by contract and unit.
  defp declaration(:units, unit), do: Map.delete(unit, :invariants)
  defp declaration(key, item) when key != :units, do: item

  defp digest(term),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()
end

case System.argv() do
  ["guard" | files] ->
    Enum.each(files, &DeclarationModel.guard_source/1)

  ["export"] ->
    DeclarationModel.export("model.json", true)

  ["export", inputs] ->
    DeclarationModel.export("model.json", true, Jason.decode!(inputs))

  ["export", inputs, phase] ->
    DeclarationModel.export("model.json", true, Jason.decode!(inputs), phase)

  ["candidate", file] ->
    DeclarationModel.export(file, false)
end
