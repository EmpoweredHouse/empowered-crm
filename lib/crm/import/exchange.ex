defmodule Crm.Import.Exchange do
  @moduledoc "Provider instants before display fallbacks. Only verified instants enter evidence."

  @spec gmail(map()) :: DateTime.t() | nil
  def gmail(%{"internalDate" => ms}) when is_binary(ms) do
    with {n, ""} when n > 0 <- Integer.parse(ms),
         {:ok, at} <- DateTime.from_unix(n, :millisecond) do
      at
    else
      _ -> nil
    end
  end

  def gmail(_), do: nil

  @spec parse(term()) :: DateTime.t() | nil
  def parse(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _} -> at
      _ -> nil
    end
  end

  def parse(_), do: nil

  @spec verified(map(), atom(), DateTime.t()) :: {atom(), DateTime.t() | nil}
  def verified(item, direction, now) do
    case candidate(item, direction) do
      {source, %DateTime{} = at} ->
        if DateTime.compare(at, now) == :gt, do: {:unknown, nil}, else: {source, at}

      _ ->
        {:unknown, nil}
    end
  end

  defp candidate(%{gmail_acceptance: at}, :incoming), do: {:gmail_internal_date, at}

  defp candidate(%{outlook: {received, sent}}, direction) do
    cond do
      received && sent && DateTime.after?(sent, received) -> nil
      direction == :incoming -> {:outlook_received_date_time, received}
      direction == :outgoing -> {:outlook_sent_date_time, sent}
    end
  end

  defp candidate(_, _), do: nil
end
