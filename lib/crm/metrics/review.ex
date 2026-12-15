defmodule Crm.Metrics.Review do
  @moduledoc "Credential and current source checks shared by Settings, the API and locked command supply."
  alias Crm.{Authorizer, CustomFields, Metrics}
  alias Crm.Metrics.{Package, Timeline}
  @save "crm.save_metric_formula"
  @find "crm.find_metric_formula"

  def access?(actor, name, params) do
    id = params["metric_id"]
    version = parse(params["version"])
    t = Timeline.get(id)
    saved = Timeline.package(t, version)
    bytes = if name == @save, do: params["formula_json"], else: saved && saved["formula_json"]
    base?(actor, name) and (is_nil(id) or is_nil(version) or allowed?(actor, t, bytes))
  end

  defp parse(s) when is_binary(s) and byte_size(s) <= 20 do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse(n) when is_integer(n), do: n
  defp parse(_), do: nil

  defp base?(actor, name) do
    Metrics.permits?(actor, name, if(name == @find, do: :query, else: :command)) and
      Authorizer.direct?(actor, name) and
      Metrics.permits?(actor, "crm.list_metrics") and Metrics.permits?(actor, "crm.find_metric")
  end

  defp allowed?(actor, %{latest: latest}, bytes) do
    kind = CustomFields.Rules.kind(latest["definition"]["record_kind"])

    CustomFields.reads?(actor, kind) and
      (not fields?(bytes) or Crm.CustomValues.allowed?(actor, kind, :current))
  end

  defp allowed?(_, _, _), do: false

  defp fields?(bytes) do
    case Package.decode(bytes) do
      {:ok, p} ->
        Enum.any?(p["bindings"], fn {_, b} -> is_map(b) and Map.has_key?(b, "field_id") end)

      _ ->
        false
    end
  end

  def find(actor, id, v, row) do
    with true <- base?(actor, @find),
         %{} = t <- Timeline.get(id),
         %{"formula_json" => bytes} = saved <- Timeline.package(t, v),
         true <- allowed?(actor, t, bytes) do
      status = status(check(bytes, t))

      data =
        Map.merge(saved, Map.take(t.latest, ~w(revision active_version enabled effective_date)))
        |> Map.put("validation_status", status)

      Crm.ReadModels.snapshot(Metrics.table(:metric_formula_history), row, data)
    else
      _ -> nil
    end
  end

  defp status({:ok, %{passed: true}}), do: "passing"
  defp status({:ok, _}), do: "failed"
  defp status(_), do: "unavailable"

  @doc "Check a candidate only for the current inactive draft. No command, result storage or live inputs."
  def preview(actor, id, v, revision, bytes) do
    with true <- base?(actor, @save),
         %{
           latest: %{
             "version" => ^v,
             "revision" => ^revision,
             "definition" => %{"mode" => "formula"}
           }
         } = t <- Timeline.get(id),
         true <-
           t.latest["active_version"] != v and is_nil(Timeline.package(t, v)) and
             allowed?(actor, t, bytes) do
      check(bytes, t, :preview)
    else
      _ -> :unavailable
    end
  end

  def saved_preview(actor, id, v) do
    with true <- base?(actor, @find),
         %{} = t <- Timeline.get(id),
         %{"formula_json" => bytes} <- Timeline.package(t, v),
         true <- allowed?(actor, t, bytes) do
      check(bytes, t)
    else
      _ -> :unavailable
    end
  end

  def facts(actor, name, c) do
    :ok = EhosContract.Store.lock(Crm.ReadModels.repo())
    t = Timeline.get(c.metric_id)
    saved = Timeline.package(t, c.version)
    bytes = if name == @save, do: c.formula_json, else: saved && saved["formula_json"]

    if base?(actor, name) and allowed?(actor, t, bytes) do
      evidence(name, c, t, saved, bytes, check(bytes, t))
    else
      {:error, :unavailable}
    end
  end

  defp evidence(@save, _, _, saved, _, result) do
    {:ok,
     %{
       package_absent: is_nil(saved),
       package_valid: result != :invalid,
       inputs_available: match?({:ok, _}, result)
     }}
  end

  defp evidence(_, c, _, _, bytes, result) do
    {:ok,
     %{
       saved_formula_json: bytes,
       inputs_available: match?({:ok, _}, result),
       examples_passed: match?({:ok, %{passed: true}}, result),
       reference: Metrics.reference(c.metric_id)
     }}
  end

  def reenable(actor, id) do
    reference = Metrics.reference(id)

    with %{active: %{"definition" => %{"mode" => "formula"}, "version" => v}} = t <-
           Timeline.get(id),
         %{"formula_json" => bytes} <- Timeline.package(t, v),
         true <-
           Authorizer.direct?(actor, "crm.set_metric_enabled") and
             Metrics.permits?(actor, "crm.list_metrics") and
             Metrics.permits?(actor, "crm.find_metric") and allowed?(actor, t, bytes),
         {:ok, %{passed: true}} <- check(bytes, t) do
      reference
    else
      %{active: %{"definition" => %{"mode" => "manual"}}} -> reference
      _ -> :unverifiable
    end
  end

  defp check(bytes, t, mode \\ :saved) do
    d = t.latest["definition"]

    with {:ok, r} <- Package.review(bytes, d["key"], d["output_type"]) do
      cond do
        !Enum.all?(r.bindings, fn {_, b} -> current?(b, d["record_kind"]) end) -> :unavailable
        consistent?(r, t) -> {:ok, r}
        mode == :preview -> :benchmark_conflict
        true -> :unavailable
      end
    end
  end

  defp consistent?(%{parameters: p}, _) when map_size(p) == 0, do: true

  defp consistent?(r, t) do
    Enum.all?(t.history, fn
      %{"formula_json" => json} ->
        {:ok, p} = Package.decode(json)

        Enum.all?(p["parameters"], fn {_, old} ->
          Enum.all?(r.parameters, fn {_, new} ->
            Map.take(old, ~w(source year version)) != Map.take(new, ~w(source year version)) or
              old == new
          end)
        end)

      _ ->
        true
    end)
  end

  defp current?(%{"synthetic" => true}, _), do: true

  defp current?(%{"field_id" => id, "version" => v, "unit" => u}, kind) do
    with true <- CustomFields.ready?(),
         %{
           "record_kind" => ^kind,
           "status" => "active",
           "version" => ^v,
           "read_scope" => "explicit_grants"
         } = field <- CustomFields.definition(id) do
      compatible?(field, u)
    else
      _ -> false
    end
  end

  @spec compatible?(map(), binary()) :: boolean()
  def compatible?(%{"field_type" => "number"}, u), do: u in ~w(day month ratio day/month)
  def compatible?(%{"field_type" => "boolean"}, u), do: u == "boolean"

  def compatible?(%{"field_type" => "money", "constraints" => constraints}, u) do
    with {:ok, %{"currency" => currency}} <- Jason.decode(constraints) do
      u in [currency, currency <> "/month", currency <> "/day"]
    else
      _ -> false
    end
  end

  def compatible?(_, _), do: false
end
