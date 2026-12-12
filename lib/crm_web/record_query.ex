defmodule CrmWeb.RecordQuery do
  @moduledoc "The contract query behind a record panel, after the page refreshes its actor."

  @doc "Reads the panel as the given member, returning its rows or the engine's refusal."
  @callback read(%EhosContract.Actor{}, String.t(), map()) ::
              {:ok, term()} | {:error, term()}

  @implementation Application.compile_env!(:crm, __MODULE__)
  @spec current() :: module()
  def current, do: @implementation
end

defmodule CrmWeb.RecordQueryImpl do
  @moduledoc "Reads a record panel through the contract engine."
  @behaviour CrmWeb.RecordQuery

  @impl true
  def read(actor, name, params), do: CrmWeb.ContractCall.query_result(actor, name, params)
end
