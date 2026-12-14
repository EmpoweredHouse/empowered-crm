defmodule Crm.Reporting.Forecast do
  @moduledoc """
  A server-held forecast pin contains only opaque source revisions and public
  policy references. Continuations require the same live inputs. Historical
  explanations still require present access to every active source.
  """
  import Ecto.Query
  alias Crm.Reporting.{Conversion, Status, Tables}
  alias EhosContract.{Codec, Consumer, Key, Model}
  alias Crm.Contracts.Opportunities
  @actions ~w(crm.list_opportunities crm.find_opportunity)
  @types ~w(crm.opportunities.created crm.opportunities.details_changed)

  @spec current(EhosContract.Actor.t()) :: {:ok, map()} | {:error, atom()}
  def current(actor) do
    with {:ok, rows, status} <- authorized(actor), do: snapshot(rows, status)
  end

  @spec board(EhosContract.Actor.t()) :: {list(), tuple()}
  def board(actor) do
    case authorized(actor) do
      {:ok, rows, status} -> {rows, snapshot(rows, status)}
      _ -> {originals(actor), {:error, :denied}}
    end
  end

  defp originals(actor) do
    case EhosContract.call({:query, "crm.list_opportunities"}, %{}, actor: actor) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  defp snapshot(rows, %{policy_version: 1} = status) do
    refs = references(rows)

    pin = %{
      revision: status.revision,
      policy: 1,
      observation: status.observation_id,
      delayed: status.delayed,
      failed: status.refresh_failed,
      sources: refs
    }

    amounts = Map.new(rows, &{&1.opportunity_id, &1.amount})

    if map_size(refs) == length(rows) and amounts == values(refs) do
      {:ok, calculate(pin, status, amounts)}
    else
      {:error, :restart}
    end
  end

  defp snapshot(_, %{revision: 0}), do: {:error, :unset}
  defp snapshot(_, _), do: {:error, :restart}

  @spec page(EhosContract.Actor.t(), map(), non_neg_integer()) :: {:ok, list()} | {:error, atom()}
  def page(actor, pin, offset) when is_integer(offset) and offset >= 0 do
    case current(actor) do
      {:ok, %{pin: ^pin, lines: lines}} -> {:ok, lines |> Enum.sort() |> Enum.slice(offset, 50)}
      _ -> {:error, :restart}
    end
  end

  @spec explain(EhosContract.Actor.t(), map()) :: {:ok, map()} | {:error, atom()}
  def explain(actor, %{policy: 1, sources: refs} = pin) do
    with {:ok, rows, _} <- authorized(actor),
         active = MapSet.new(rows, & &1.opportunity_id),
         true <- Enum.all?(Map.keys(refs), &MapSet.member?(active, &1)),
         %{policy_version: 1} = setting <- Status.historical(pin.revision),
         amounts = values(refs),
         true <- map_size(amounts) == map_size(refs),
         true <- is_nil(pin.observation) or not is_nil(Tables.get(pin.observation)) do
      {:ok, calculate(pin, setting, amounts)}
    else
      _ -> {:error, :unavailable}
    end
  end

  def explain(_, _), do: {:error, :unavailable}

  defp authorized(actor) do
    with true <- Status.ready?(),
         true <- Crm.Authorizer.permits?(actor, Opportunities, "opportunity_id", @actions),
         {:ok, status} <-
           EhosContract.call({:query, "crm.find_reporting_currency"}, %{}, actor: actor),
         {:ok, rows} <- EhosContract.call({:query, "crm.list_opportunities"}, %{}, actor: actor) do
      {:ok, rows, status}
    else
      _ -> {:error, :denied}
    end
  end

  defp references(rows) do
    keys =
      Map.new(rows, fn r -> {Key.stream(:opportunity, [r.opportunity_id]), r.opportunity_id} end)

    keys
    |> Map.keys()
    |> Enum.chunk_every(500)
    |> Enum.flat_map(fn batch ->
      Crm.Repo.all(
        from(e in EhosContract.Event,
          where: e.stream_id in ^batch,
          group_by: e.stream_id,
          select:
            {e.stream_id, {filter(max(e.position), e.type in @types), max(e.stream_version)}}
        ),
        log: false
      )
    end)
    |> Map.new(fn {stream, pos} -> {Map.fetch!(keys, stream), pos} end)
  end

  defp values(refs) do
    refs
    |> Map.values()
    |> Enum.map(&elem(&1, 0))
    |> Enum.reject(&is_nil/1)
    |> Enum.chunk_every(500)
    |> Enum.flat_map(fn batch ->
      events =
        Crm.Repo.all(
          from(e in EhosContract.Event, where: e.position in ^batch and e.type in @types),
          log: false
        )

      allowed =
        Enum.filter(events, fn e ->
          match?({position, _} when position == e.position, refs[e.payload["opportunity_id"]])
        end)

      Consumer.decode_all!(Model.fetch(Opportunities), Codec.values(Crm.Domain), allowed)
    end)
    |> Map.new(&{&1.opportunity_id, &1.amount})
  end

  defp calculate(pin, status, amounts) do
    table = Tables.get(pin.observation)
    quotes = Conversion.quotes(table)
    target = status.currency_code

    computed =
      Map.new(amounts, fn {id, value} -> {id, Conversion.compute(value, target, quotes)} end)

    lines =
      Map.new(computed, fn {id, value} ->
        {id, if(is_integer(value), do: value, else: :incomplete)}
      end)

    %{
      pin: pin,
      lines: lines,
      issues: Map.reject(computed, fn {_, value} -> is_integer(value) end),
      currency: target,
      date: table && table.publication_date,
      delayed: Map.get(pin, :delayed),
      failed: Map.get(pin, :failed),
      total: Conversion.sum(Map.values(lines))
    }
  end
end
