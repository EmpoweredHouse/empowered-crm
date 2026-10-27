defmodule CrmWeb.Live.Labels do
  @moduledoc """
  The words the pages show for the domain's enums, read from `Crm.Domain` itself, so a stage or
  a status is named in one place.
  """

  @doc "The choices of the enum `name`, in the domain's order: `[{value, label}]`."
  @spec choices(atom()) :: [{atom(), String.t()}]
  def choices(name) do
    %{type: {:enum, choices}} = Map.fetch!(EhOsContract.Codec.values(Crm.Domain), name)
    choices
  end

  @doc "The choices as a select's options, `[{label, value}]`."
  @spec options(atom()) :: [{String.t(), String.t()}]
  def options(name), do: for({value, label} <- choices(name), do: {label, Atom.to_string(value)})

  @doc "The label of `value` in the enum `name`."
  @spec label(atom(), atom() | nil) :: String.t() | nil
  def label(_name, nil), do: nil
  def label(name, value), do: name |> choices() |> Keyword.get(value, to_string(value))

  @doc "An opportunity's stage, as people read it."
  def stage(stage), do: label(:opportunity_stage, stage)

  @doc "A task's status, as people read it."
  def status(status), do: label(:task_status, status)

  @doc "The value of the enum `name` a form sent, or nil when it is none of them."
  @spec parse(atom(), String.t() | nil) :: atom() | nil
  def parse(name, text) do
    Enum.find_value(choices(name), fn {value, _label} ->
      if Atom.to_string(value) == text, do: value
    end)
  end
end
