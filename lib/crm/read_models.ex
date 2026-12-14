defmodule Crm.ReadModels do
  @moduledoc """
  How the read models keep their rows. Each table holds a row's fields as the contract declares
  them, in the log's form, in its `data` column, and beside it the columns its queries filter and
  sort by, which the read model derives from the row. So a query answers exactly the row the read
  model declares, and a table changes shape only when a query needs a new column.

  A table is described by `t:t/0`: the contract, the read model's name, the table, its key
  column, and the function that derives the columns from a row.
  """

  import Ecto.Query

  alias EhosContract.{Codec, Erased, Model}

  @enforce_keys [:contract, :read_model, :table, :key]
  defstruct [:contract, :read_model, :table, :key, columns: &__MODULE__.no_columns/1]

  @type t :: %__MODULE__{
          contract: module(),
          read_model: atom(),
          table: String.t(),
          key: atom(),
          columns: (map() -> map())
        }

  @doc false
  def no_columns(_row), do: %{}

  @doc "The repo the engine and the read models write through."
  def repo, do: EhosContract.Config.fetch!(:repo)

  @doc "Keep nested queries on one database snapshot without blocking appenders."
  @spec consistent((-> result)) :: result when result: term()
  def consistent(read) do
    if repo().in_transaction?() or sandbox_transaction?() do
      read.()
    else
      {:ok, result} =
        repo().transaction(fn ->
          repo().query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
          read.()
        end)

      result
    end
  end

  # Sandbox rollback tests already own a transaction. Committed race tests use
  # the same pool with sandbox: false and need the production isolation level.
  defp sandbox_transaction? do
    repo().config()[:pool] == Ecto.Adapters.SQL.Sandbox and
      DBConnection.status(Ecto.Adapter.lookup_meta(repo()).pid, pool: DBConnection.Ownership) ==
        :transaction
  end

  @doc "Writes `row`, a map of the read model's fields, over whatever its key held."
  @spec put(t(), map()) :: :ok
  def put(%__MODULE__{} = t, row) do
    row = clear_erased(row)
    data = Codec.encode(fields(t), row, values(t))
    record = Map.merge(t.columns.(row), %{t.key => Map.fetch!(row, t.key), data: data})

    repo().insert_all(t.table, [record],
      on_conflict: {:replace, Map.keys(record) -- [t.key]},
      conflict_target: t.key
    )

    :ok
  end

  @doc "The row under `id`, as a map of the read model's fields, or nil."
  @spec get(t(), String.t()) :: map() | nil
  def get(%__MODULE__{} = t, id) do
    case repo().one(from(r in t.table, where: field(r, ^t.key) == ^id, select: r.data)) do
      nil -> nil
      data -> decode(t, data)
    end
  end

  @doc "Changes the row under `id` with `fun`; a row that is not there stays absent."
  @spec update(t(), String.t(), (map() -> map())) :: :ok
  def update(%__MODULE__{} = t, id, fun) do
    case get(t, id) do
      nil -> :ok
      row -> put(t, fun.(row))
    end
  end

  @doc "Changes with `fun` every row `query`, a query of the table, selects."
  @spec update_all(t(), Ecto.Queryable.t(), (map() -> map())) :: :ok
  def update_all(%__MODULE__{} = t, query, fun) do
    query
    |> select([r], field(r, ^t.key))
    |> repo().all()
    |> Enum.each(&__MODULE__.update(t, &1, fun))
  end

  @doc "Deletes the row under `id`."
  @spec delete(t(), String.t()) :: :ok
  def delete(%__MODULE__{} = t, id) do
    repo().delete_all(from(r in t.table, where: field(r, ^t.key) == ^id))
    :ok
  end

  @doc "Deletes every row, for a rebuild."
  @spec reset(t()) :: :ok
  def reset(%__MODULE__{} = t) do
    repo().delete_all(t.table)
    :ok
  end

  @doc "The rows `query`, a query of the table, selects, each as the read model's `row` struct."
  @spec rows(t(), Ecto.Queryable.t(), module()) :: [struct()]
  def rows(t, query, row), do: rows(t, query, row, [])

  @spec rows(t(), Ecto.Queryable.t(), module(), keyword()) :: [struct()]
  def rows(%__MODULE__{} = t, query, row, opts) do
    query
    |> select([r], r.data)
    |> repo().all(opts)
    |> Enum.map(&struct!(row, decode(t, &1)))
  end

  @doc "The row `query` selects as the read model's `row` struct, or nil."
  @spec row(t(), Ecto.Queryable.t(), module()) :: struct() | nil
  def row(t, query, row) do
    case rows(t, query, row) do
      [] -> nil
      [one | _] -> one
    end
  end

  @doc "When an event happened, as the log keeps it."
  @spec at(struct()) :: DateTime.t()
  def at(%{__meta__: %{occurred_at: %DateTime{} = at}}), do: at

  @doc """
  The workspace member who acted, when a person did, by their EHOS subject: from the actor an
  event is dispatched with, or from the log's form of it, `"actor:<subject>"`, once read back.
  """
  @spec member(struct()) :: String.t() | nil
  def member(%{__meta__: %{actor: %EhosContract.Actor{kind: :credential, subject: subject}}}),
    do: subject

  def member(%{__meta__: %{actor: "actor:" <> subject}}), do: subject
  def member(_event), do: nil

  @doc "The fields of a struct that the read model's row shares with it."
  @spec take(struct(), [atom()]) :: map()
  def take(struct, names), do: struct |> Map.from_struct() |> Map.take(names)

  @doc "Decode a verified snapshot using its declared read model."
  def snapshot(t, row, data), do: struct!(row, decode(t, data))

  defp decode(t, data) do
    {:ok, row} = Codec.decode(fields(t), data, values(t))
    row
  end

  # A personal value read back after its subject was erased is kept as nothing.
  defp clear_erased(%Erased{}), do: nil
  defp clear_erased(%{__struct__: _} = struct), do: struct
  defp clear_erased(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, clear_erased(v)} end)
  defp clear_erased(list) when is_list(list), do: Enum.map(list, &clear_erased/1)
  defp clear_erased(value), do: value

  defp fields(t) do
    t.contract
    |> Model.fetch()
    |> Map.fetch!(:read_models)
    |> Enum.find(&(&1.name == t.read_model))
    |> Map.fetch!(:fields)
  end

  defp values(t), do: t.contract |> Model.fetch() |> Map.fetch!(:domain) |> Codec.values()
end
