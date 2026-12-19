defmodule Crm.Tasks.Eligibility.Evidence do
  @moduledoc "The source of current CRM eligibility and record read decisions for one recipient."

  @type target :: %{kind: :company | :person | :opportunity, id: String.t()}
  @type snapshot :: %{
          optional(:crm) => boolean() | nil,
          environment: String.t(),
          subject: String.t(),
          reads: %{optional(target()) => boolean() | nil}
        }

  @doc """
  Fetch fresh evidence for the given environment, opaque subject and every requested target.
  Report an outage as :unverifiable. Missing decisions never establish a denial or permission.
  """
  @callback fetch(String.t(), String.t(), [target()]) :: snapshot() | :unverifiable
end

defmodule Crm.Tasks.Eligibility do
  @moduledoc """
  Internal recipient checks. The caller supplies a trusted environment and an Evidence
  implementation, never request parameters, and the complete current and intended links.
  Selection grants no authority. Check again at submission with fresh links.
  """

  alias Crm.Tasks.Eligibility.Evidence

  @type source :: {String.t(), module()}
  @type subject :: String.t()
  @type decision :: :eligible | :ineligible | :unverifiable
  @page_size 20

  @doc "Filter up to 20 subjects in order. Withhold the entire page if verification is incomplete."
  @spec candidates(source(), [subject()], [Evidence.target()]) ::
          {:ok, [subject()]} | :unverifiable
  def candidates(source, subjects, links) do
    if valid_source?(source) and valid_page?(subjects, @page_size) and valid_links?(links) do
      select(Enum.uniq(subjects), source, Enum.uniq(links), [])
    else
      :unverifiable
    end
  end

  @doc "Fetch a new decision for one subject. An unavailable check does not imply revocation."
  @spec check(source(), subject(), [Evidence.target()]) :: decision()
  def check(source, subject, links) do
    if valid_source?(source) and identifier?(subject) and valid_links?(links) do
      verify(source, subject, Enum.uniq(links))
    else
      :unverifiable
    end
  end

  defp select([], _, _, selected), do: {:ok, Enum.reverse(selected)}

  defp select([subject | rest], source, links, selected) do
    case verify(source, subject, links) do
      :eligible -> select(rest, source, links, [subject | selected])
      :ineligible -> select(rest, source, links, selected)
      :unverifiable -> :unverifiable
    end
  end

  defp verify({environment, evidence}, subject, links) do
    case evidence.fetch(environment, subject, links) do
      %{environment: ^environment, subject: ^subject, crm: crm, reads: reads}
      when is_boolean(crm) and is_map(reads) ->
        decide(crm, Enum.map(links, &Map.get(reads, &1)))

      _ ->
        :unverifiable
    end
  end

  defp decide(crm, reads) do
    cond do
      not Enum.all?(reads, &is_boolean/1) -> :unverifiable
      crm and Enum.all?(reads) -> :eligible
      true -> :ineligible
    end
  end

  defp valid_source?({environment, evidence}) when is_atom(evidence) do
    identifier?(environment) and Code.ensure_loaded?(evidence) and
      function_exported?(evidence, :fetch, 3)
  end

  defp valid_source?(_), do: false

  defp valid_page?([], _), do: true

  defp valid_page?([subject | rest], remaining) when remaining > 0,
    do: identifier?(subject) and valid_page?(rest, remaining - 1)

  defp valid_page?(_, _), do: false

  defp valid_links?([]), do: true

  defp valid_links?([%{kind: kind, id: id} = link | rest])
       when map_size(link) == 2 and kind in [:company, :person, :opportunity],
       do: identifier?(id) and valid_links?(rest)

  defp valid_links?(_), do: false

  defp identifier?(id), do: is_binary(id) and String.valid?(id) and String.trim(id) != ""
end
