defmodule Crm.Reporting.Feed do
  @moduledoc "Strict daily XML grammar. Only the ECB envelope and decimal quotes are accepted."
  alias Crm.Reporting.Calendar
  @source "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml"
  def source, do: @source

  @envelope ~r/\A\s*(?:<\?xml\s+version=(?:"1\.0"|'1\.0')(?:\s+encoding=(?:"UTF-8"|'UTF-8'))?\s*\?>\s*)?<gesmes:Envelope\s+xmlns:gesmes="http:\/\/www\.gesmes\.org\/xml\/2002-08-01"\s+xmlns="http:\/\/www\.ecb\.int\/vocabulary\/2002-08-01\/eurofxref"\s*>\s*<gesmes:subject>Reference rates<\/gesmes:subject>\s*<gesmes:Sender>\s*<gesmes:name>European Central Bank<\/gesmes:name>\s*<\/gesmes:Sender>\s*<Cube>\s*<Cube\s+time=(['"])(\d{4}-\d\d-\d\d)\1\s*>([^!&?]+)<\/Cube>\s*<\/Cube>\s*<\/gesmes:Envelope>\s*\z/
  @quote ~r/\A\s*<Cube\s+currency=(['"])([A-Z]{3})\1\s+rate=(['"])(\d{1,9}(?:\.\d{1,12})?)\3\s*\/>/
  @spec parse(binary(), DateTime.t()) :: {:ok, map()} | {:error, :invalid}
  def parse(body, now) when is_binary(body) and byte_size(body) <= 32768 do
    with [_, _, iso, inside] <- Regex.run(@envelope, body),
         {:ok, date} <- Date.from_iso8601(iso),
         true <-
           date.year >= 1999 and Calendar.open?(date) and
             not Date.after?(date, DateTime.to_date(now)),
         {:ok, pairs} <- quotes(inside, %{}) do
      canonical = pairs |> Enum.sort() |> Enum.map_join(",", fn {k, v} -> k <> "=" <> v end)
      digest = :crypto.hash(:sha256, iso <> "\n" <> canonical) |> Base.encode16(case: :lower)

      {:ok,
       %{
         source: @source,
         publication_date: date,
         retrieved_at: now,
         format_version: 1,
         canonical_quotes: canonical,
         digest: digest
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  def parse(_, _), do: {:error, :invalid}

  defp quotes(rest, acc) do
    case Regex.run(@quote, rest) do
      [match, _, code, _, value]
      when code != "EUR" and not is_map_key(acc, code) and map_size(acc) < 64 ->
        add_quote(
          binary_part(rest, byte_size(match), byte_size(rest) - byte_size(match)),
          acc,
          code,
          Decimal.new(value)
        )

      nil when map_size(acc) > 0 ->
        if Regex.match?(~r/\A\s*\z/, rest), do: {:ok, acc}, else: :invalid

      _ ->
        :invalid
    end
  end

  defp add_quote(_, _, _, %Decimal{coef: 0}), do: :invalid

  defp add_quote(rest, acc, code, value),
    do: quotes(rest, Map.put(acc, code, Decimal.to_string(Decimal.normalize(value), :normal)))
end
