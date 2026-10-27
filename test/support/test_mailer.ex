defmodule Crm.Campaigns.TestMailer do
  @moduledoc """
  EHOS's mail API, stood in for in the tests: each call is sent to the test's process as
  `{:delivered, message}`, and answered as the test says with `answer/1`, the relay taking each
  message by default.
  """

  @doc "Answers the next calls with `answer`, a function of the message."
  def answer(fun), do: Process.put(__MODULE__, fun)

  @doc false
  def deliver(message) do
    send(self(), {:delivered, message})

    case Process.get(__MODULE__) do
      nil ->
        {:ok,
         for _recipient <- message[:to] do
           %{sent?: true, message_id: "<#{System.unique_integer([:positive])}@relay>"}
         end}

      fun ->
        fun.(message)
    end
  end
end
