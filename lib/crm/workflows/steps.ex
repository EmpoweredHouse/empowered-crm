defmodule Crm.Workflows.Steps do
  @moduledoc """
  What a workflow's step may call: the commands and queries whose `by:` names `:workflow`, read
  from the contracts, so widening a command's `by:` is all it takes. A step that records,
  creates, updates or deletes calls a command; one that finds calls a query; the others call
  nothing.
  """

  alias EhOsContract.Model

  @commands [:create_record, :update_record, :delete_record]

  @doc "The capabilities a workflow may call, by kind: `%{command: [...], query: [...]}`."
  @spec allowed() :: %{command: [String.t()], query: [String.t()]}
  def allowed do
    models = Enum.map(EhOsContract.Registry.contracts(), &Model.fetch/1)

    %{
      command:
        for(m <- models, c <- m.commands, :workflow in List.wrap(c.by), do: "crm.#{c.name}"),
      query: for(m <- models, q <- m.queries, :workflow in List.wrap(q.by), do: "crm.#{q.name}")
    }
  end

  @doc "Whether every step calls what its kind may."
  @spec valid?([map()]) :: boolean()
  def valid?(steps) do
    allowed = allowed()

    Enum.all?(steps, fn step ->
      step = if is_struct(step), do: Map.from_struct(step), else: step

      cond do
        step.kind in @commands -> step[:capability] in allowed.command
        step.kind == :find_records -> step[:capability] in allowed.query
        true -> true
      end
    end)
  end

  @doc "The contract and declaration a capability names."
  @spec find(String.t()) :: {module(), map(), :command | :query} | nil
  def find("crm." <> name) do
    Enum.find_value(EhOsContract.Registry.contracts(), fn contract ->
      model = Model.fetch(contract)

      cond do
        c = Enum.find(model.commands, &(Atom.to_string(&1.name) == name)) ->
          {contract, c, :command}

        q = Enum.find(model.queries, &(Atom.to_string(&1.name) == name)) ->
          {contract, q, :query}

        true ->
          nil
      end
    end)
  end

  def find(_other), do: nil
end
