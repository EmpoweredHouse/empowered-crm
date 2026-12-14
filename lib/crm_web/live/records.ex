defmodule CrmWeb.Live.Records do
  @moduledoc """
  What the CRM's pages share about records: searching and sorting the rows a query answered,
  which the page does itself since the queries filter only on what the contracts declare; how a
  value is shown; and how a form's text becomes a command's field (`blank/1`, `money/2`,
  `date/1`).
  """

  @doc "The rows whose `text` contains `search`, in any case; all of them for an empty search."
  @spec search([struct()], String.t() | nil, (struct() -> [String.t() | nil])) :: [struct()]
  def search(rows, search, _text) when search in [nil, ""], do: rows

  def search(rows, search, text) do
    needle = String.downcase(String.trim(search))

    Enum.filter(rows, fn row ->
      row |> text.() |> Enum.reject(&is_nil/1) |> Enum.any?(&(String.downcase(&1) =~ needle))
    end)
  end

  @doc "The rows sorted by `key`, ascending (`\"asc\"`) or descending, those without a key last."
  @spec sort([struct()], (struct() -> term()), String.t()) :: [struct()]
  def sort(rows, key, dir) do
    {with, without} = Enum.split_with(rows, &(key.(&1) not in [nil, ""]))
    sorted = Enum.sort_by(with, &comparable(key.(&1)), if(dir == "desc", do: :desc, else: :asc))
    sorted ++ without
  end

  defp comparable(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
  defp comparable(value) when is_binary(value), do: String.downcase(value)
  defp comparable(value), do: value

  @doc "A person's name as people read it, or their primary email, or a placeholder."
  @spec person_name(map() | nil) :: String.t()
  def person_name(nil), do: "Unknown person"

  def person_name(row) do
    name =
      [get(row.name, :first_name), get(row.name, :last_name)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    cond do
      name != "" -> name
      email = get(row.emails, :primary_email) -> email
      true -> "Unnamed person"
    end
  end

  @doc "A record's name, or a placeholder."
  @spec name(String.t() | nil, String.t()) :: String.t()
  def name(value, placeholder) when value in [nil, ""], do: placeholder
  def name(value, _placeholder), do: value

  @doc "The primary link of a links value, or nil."
  @spec url(map() | nil) :: String.t() | nil
  def url(links), do: get(links, :primary_link_url)

  @doc "An amount as `1,250.00 USD`, or nil."
  @spec money(map() | nil) :: String.t() | nil
  def money(nil), do: nil

  def money(%{amount_micros: micros, currency_code: code}) when is_integer(micros) do
    whole = div(micros, 1_000_000)

    fraction =
      micros
      |> rem(1_000_000)
      |> abs()
      |> Integer.to_string()
      |> String.pad_leading(6, "0")
      |> String.trim_trailing("0")
      |> String.pad_trailing(2, "0")

    sign = if micros < 0 and whole == 0, do: "-", else: ""
    "#{sign}#{group(whole)}.#{fraction} #{code}"
  end

  def money(_other), do: nil

  defp group(int) do
    int
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc "A timestamp's day, `2026-10-05`, or nil."
  @spec day(DateTime.t() | nil) :: String.t() | nil
  def day(%DateTime{} = at), do: at |> DateTime.to_date() |> Date.to_iso8601()
  def day(_none), do: nil

  @doc "A timestamp as `2026-10-05 15:00 UTC`, or nil."
  @spec at(DateTime.t() | nil) :: String.t() | nil
  def at(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M UTC")
  def at(_none), do: nil

  @doc "When a record was added and last changed, as a record's page says it under its name."
  @spec added_and_changed(map()) :: String.t()
  def added_and_changed(%{added_at: added, changed_at: changed}),
    do: "Added #{day(added)}, changed #{day(changed)}"

  @doc "A form's text, trimmed, or nil when there is none."
  @spec blank(term()) :: String.t() | nil
  def blank(nil), do: nil

  def blank(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  @doc "A blank pair is optional. Invalid pairs must not clear an existing value."
  @spec money(term(), term()) :: map() | nil | :invalid_money
  def money(amount, currency)
      when (is_nil(amount) or is_binary(amount)) and (is_nil(currency) or is_binary(currency)) do
    parse_money(blank(amount), blank(currency))
  end

  def money(_, _), do: :invalid_money
  defp parse_money(nil, nil), do: nil

  defp parse_money(amount, code) when is_binary(amount) and is_binary(code) do
    with true <- Regex.match?(~r/\A-?[0-9]{1,13}(?:\.[0-9]{1,6})?\z/, amount),
         true <- Regex.match?(~r/\A[a-zA-Z]{3}\z/, code),
         micros = amount |> Decimal.new() |> Decimal.mult(1_000_000) |> Decimal.to_integer(),
         true <- micros in -9_223_372_036_854_775_808..9_223_372_036_854_775_807 do
      %{amount_micros: micros, currency_code: String.upcase(code)}
    else
      _ -> :invalid_money
    end
  end

  defp parse_money(_, _), do: :invalid_money

  @doc "A form's amount, as its number: `1250.5` for 1,250.50."
  @spec amount(map() | nil) :: String.t() | nil
  def amount(%{amount_micros: micros}) when is_integer(micros),
    do:
      micros
      |> Decimal.new()
      |> Decimal.div(1_000_000)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)

  def amount(_none), do: nil

  @doc "A form's day, `2026-10-05`, as a timestamp at midnight UTC, or nil."
  @spec date(String.t() | nil) :: String.t() | nil
  def date(text) do
    with day when is_binary(day) <- blank(text), {:ok, date} <- Date.from_iso8601(day) do
      date |> DateTime.new!(~T[00:00:00]) |> DateTime.to_iso8601()
    else
      _none -> nil
    end
  end

  @doc "A links value with `url` as its primary link, keeping the rest of `links`."
  @spec links(map() | nil, String.t() | nil) :: map() | nil
  def links(links, url) do
    case {blank(url), links} do
      {nil, nil} -> nil
      {url, nil} -> %{primary_link_url: url}
      {url, links} -> links |> to_map() |> Map.put(:primary_link_url, url)
    end
  end

  @doc "A value read from a row, struct or map, as a plain map."
  @spec to_map(map() | nil) :: map() | nil
  def to_map(nil), do: nil
  def to_map(%{__struct__: _} = struct), do: Map.from_struct(struct)
  def to_map(map) when is_map(map), do: map

  @doc "The field `key` of a value that may be nil."
  @spec get(map() | nil, atom()) :: term()
  def get(nil, _key), do: nil
  def get(value, key), do: value |> to_map() |> Map.get(key)
end
