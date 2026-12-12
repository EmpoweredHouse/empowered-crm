defmodule CrmWeb.RecordCommand do
  @moduledoc "The command boundary for a multi-step record submission."

  @doc "Sends one step as the current member, returning its accepted receipt or refusal."
  @callback command(CrmWeb.ContractCall.as(), String.t(), map(), String.t()) ::
              {:ok, EhosContract.Receipt.t()} | {:error, String.t()}

  @implementation Application.compile_env!(:crm, __MODULE__)
  @spec current() :: module()
  def current, do: @implementation
end
