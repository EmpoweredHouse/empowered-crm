defmodule Crm.Workflows.Template do
  @moduledoc """
  A step's placeholders, `{{trigger.record_id}}`, `{{steps.0.id}}`, `{{steps.1.count}}`,
  `{{item.name}}`, filled from what the run knows. A JSON string that is a placeholder alone takes
  the value whole, of whatever type; one inside text takes it as text. A test is
  `left operator right`, with `==`, `!=`, `>`, `<`, `>=` or `<=`.
  """

  @placeholder ~r/\{\{\s*([\w.]+)\s*\}\}/

  @doc "A step's JSON input, decoded and filled."
  @spec input(String.t() | nil, map()) :: {:ok, map()} | {:error, String.t()}
  def input(nil, _context), do: {:ok, %{}}
  def input("", _context), do: {:ok, %{}}

  def input(json, context) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> {:ok, fill(map, context)}
      _other -> {:error, "input_is_not_json"}
    end
  end

  @doc "Text with its placeholders filled."
  @spec text(String.t() | nil, map()) :: String.t()
  def text(nil, _context), do: ""

  def text(text, context),
    do: Regex.replace(@placeholder, text, fn _all, path -> to_text(value(path, context)) end)

  @doc "Whether a test holds."
  @spec holds?(String.t() | nil, map()) :: boolean()
  def holds?(condition, context) do
    case Regex.run(~r/^(.*?)\s*(==|!=|>=|<=|>|<)\s*(.*)$/, String.trim(condition || "")) do
      [_, left, op, right] ->
        compare(op, scalar(text(left, context)), scalar(text(right, context)))

      _no_test ->
        false
    end
  end

  defp compare("==", a, b), do: a == b
  defp compare("!=", a, b), do: a != b

  defp compare(op, a, b) when is_number(a) and is_number(b),
    do: apply(Kernel, String.to_existing_atom(op), [a, b])

  defp compare(_op, _a, _b), do: false

  defp scalar(text) do
    text = text |> String.trim() |> String.trim("\"")

    case Float.parse(text) do
      {number, ""} -> number
      _text -> text
    end
  end

  defp fill(map, context) when is_map(map),
    do: Map.new(map, fn {k, v} -> {k, fill(v, context)} end)

  defp fill(list, context) when is_list(list), do: Enum.map(list, &fill(&1, context))

  defp fill(text, context) when is_binary(text) do
    case Regex.run(@placeholder, text) do
      [^text, path] -> value(path, context)
      _text -> text(text, context)
    end
  end

  defp fill(value, _context), do: value

  defp value(path, context) do
    Enum.reduce_while(String.split(path, "."), context, fn key, at ->
      case at do
        %{} -> {:cont, Map.get(at, key)}
        list when is_list(list) -> {:cont, Enum.at(list, String.to_integer(key))}
        _other -> {:halt, nil}
      end
    end)
  rescue
    ArgumentError -> nil
  end

  defp to_text(nil), do: ""
  defp to_text(value) when is_binary(value), do: value
  defp to_text(value) when is_map(value) or is_list(value), do: Jason.encode!(value)
  defp to_text(value), do: to_string(value)
end
