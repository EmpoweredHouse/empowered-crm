defmodule Crm.Import.Addresses do
  @moduledoc """
  Email addresses as mail headers write them, `"Brian Chesky" <brian@airbnb.com>, anna@x.org`,
  read into `%{handle: "brian@airbnb.com", display_name: "Brian Chesky"}`, the handle in lower
  case.
  """

  @doc "The addresses of a header's value."
  @spec parse(String.t() | nil) :: [%{handle: String.t(), display_name: String.t() | nil}]
  def parse(nil), do: []

  def parse(header) do
    header
    |> split()
    |> Enum.map(&one/1)
    |> Enum.reject(&is_nil/1)
  end

  # Commas inside a quoted name do not split it.
  defp split(header) do
    {parts, current, _quoted} =
      header
      |> String.graphemes()
      |> Enum.reduce({[], "", false}, fn
        "\"", {parts, current, quoted} -> {parts, current <> "\"", not quoted}
        ",", {parts, current, false} -> {[current | parts], "", false}
        char, {parts, current, quoted} -> {parts, current <> char, quoted}
      end)

    Enum.reverse([current | parts])
  end

  defp one(part) do
    part = String.trim(part)

    case Regex.run(~r/^(.*)<([^>]+)>$/, part) do
      [_, name, address] -> address(address, name)
      nil -> address(part, nil)
    end
  end

  defp address(address, name) do
    address = address |> String.trim() |> String.downcase()

    if address =~ ~r/^[^@\s]+@[^@\s]+$/ do
      %{handle: address, display_name: name(name)}
    end
  end

  defp name(nil), do: nil

  defp name(name) do
    case name |> String.trim() |> String.trim("\"") |> String.trim() do
      "" -> nil
      name -> name
    end
  end
end
