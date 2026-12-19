defmodule Crm.Workflows.Calls do
  @moduledoc """
  A step's command or query, called as `:workflow`: its JSON input decoded against the
  declaration as `/api` decodes a caller's, the fields the host supplies answered by
  `Crm.Supplier`, since a system actor's command asks no supplier, then dispatched or asked. Only
  what `Crm.Workflows.Steps.allowed/0` lists is called.
  """

  alias Crm.Workflows.Steps
  alias EhosContract.{Actor, Codec, Model, Supplier}

  @actor Actor.system(:workflow)

  @doc "Sends the command `capability` with `input`; answers the identity it went to."
  @spec command(String.t(), map(), String.t()) :: {:ok, map()} | {:error, String.t()}
  def command(capability, input, key) do
    with true <- capability in Steps.allowed().command || {:error, "not_allowed"},
         {contract, declaration, :command} <- Steps.find(capability) do
      execute(contract, Model.fetch(contract), declaration, input, key)
    end
  end

  # Only a partial task edit needs the current row before decoding. Omission
  # and explicit null become identical once decoded.
  defp execute(
         contract,
         model,
         %{name: :edit_task} = declaration,
         %{"task_id" => id} = input,
         key
       )
       when is_binary(id) and not is_map_key(input, "due_at") and
              not is_map_key(input, "due_kind") do
    locked(fn ->
      with true <- tasks_current?() || {:error, "unavailable"},
           %{} = row <-
             Crm.ReadModels.get(Crm.Tasks.TasksTable.table(), id) || {:error, "unavailable"},
           deadline = plain(Map.take(row, [:due_at, :due_kind])),
           {:ok, decoded} <- decode(model, declaration.fields, Map.merge(input, deadline)) do
        dispatch(contract, model, declaration, decoded, key)
      end
    end)
  end

  defp execute(contract, model, declaration, input, key) do
    with {:ok, decoded} <- decode(model, declaration.fields, input) do
      locked(fn -> dispatch(contract, model, declaration, decoded, key) end)
    end
  end

  # Reset takes the same append lock. During replay even a present row can be stale.
  defp tasks_current? do
    case Crm.ReadModels.repo().get(EhosContract.SubscriptionRecord, "crm.tasks:read_model:tasks") do
      %{mode: "inline", status: "running"} -> true
      nil -> EhosContract.Config.fetch!(:subscriptions) == :manual
      _ -> false
    end
  end

  defp locked(fun) do
    repo = Crm.ReadModels.repo()

    {:ok, result} =
      repo.transaction(fn ->
        :ok = EhosContract.Store.lock(repo)
        fun.()
      end)

    result
  end

  # What the host supplies is asked under the engine's append lock, in the transaction of the
  # dispatch, as the engine asks it for a member's command.
  defp dispatch(contract, model, declaration, decoded, key) do
    with {:ok, supplied} <- supply(declaration, decoded) do
      struct =
        struct!(Model.module_for(model, :command, declaration.name), Map.merge(decoded, supplied))

      case EhosContract.dispatch(contract, struct, actor: @actor, idempotency_key: key) do
        {:ok, receipt} ->
          if declaration.name != :change_task_status or
               Crm.Tasks.StatusHistory.matches?(receipt, plain(decoded)),
             do: {:ok, Map.new(receipt.identity, fn {k, v} -> {Atom.to_string(k), v} end)},
             else: {:error, "changed_submission"}

        {:error, %EhosContract.Rejection{invariant: rule}} ->
          {:error, Atom.to_string(rule)}

        {:error, reason} ->
          {:error, reason(reason)}
      end
    end
  end

  @doc "Asks the query `capability` with `params`; answers its rows as plain maps."
  @spec query(String.t(), map()) :: {:ok, [map()]} | {:error, String.t()}
  def query(capability, params) do
    with true <- capability in Steps.allowed().query || {:error, "not_allowed"},
         {contract, declaration, :query} <- Steps.find(capability),
         model = Model.fetch(contract),
         {:ok, decoded} <- decode(model, declaration.params, params),
         struct = struct!(Model.module_for(model, :query, declaration.name), decoded),
         {:ok, answer} <- EhosContract.query(contract, struct, actor: @actor) do
      {:ok, answer |> List.wrap() |> Enum.reject(&is_nil/1) |> Enum.map(&plain/1)}
    else
      {:error, reason} -> {:error, reason(reason)}
      true -> {:error, "not_allowed"}
      nil -> {:error, "not_allowed"}
    end
  end

  # A row as its step keeps it: string keys, enums and times as text, as JSON would carry it.
  defp plain(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp plain(%Decimal{} = d), do: Decimal.to_string(d)
  defp plain(%{__struct__: _} = s), do: s |> Map.from_struct() |> Map.drop([:__meta__]) |> plain()
  defp plain(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), plain(v)} end)
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)
  defp plain(atom) when is_atom(atom) and atom not in [nil, true, false], do: Atom.to_string(atom)
  defp plain(value), do: value

  defp decode(model, fields, input) do
    case Codec.decode(fields -- Supplier.fields(fields), input, Codec.values(model.domain)) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _problems} -> {:error, "invalid_input"}
    end
  end

  defp supply(declaration, decoded) do
    case Supplier.fields(declaration.fields) do
      [] -> {:ok, %{}}
      _some -> Crm.Supplier.supply(@actor, %{name: declaration.name, given: decoded})
    end
  end

  defp reason(reason) when is_binary(reason), do: reason
  defp reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason({kind, _detail}) when is_atom(kind), do: Atom.to_string(kind)
  defp reason(_other), do: "refused"
end
