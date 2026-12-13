defmodule Crm.DirectorySearch do
  @moduledoc "Literal display-name matching and stable pages shared by the directory queries."

  import Ecto.Query

  @page_size 20

  @doc "Reads at most one page of IDs and labels from the active records."
  @spec page(Ecto.Query.t(), String.t(), integer() | nil) :: [{String.t(), String.t()}]
  def page(records, term, nil), do: page(records, term, 1)

  def page(records, term, page) when byte_size(term) <= 128 and page in 1..100 do
    case String.trim(term) do
      "" -> []
      text -> matches(records, text, (page - 1) * @page_size)
    end
  end

  def page(_, _, _), do: []

  defp matches(records, text, offset) do
    # The database default can be C, where lower leaves accented letters unchanged.
    # Fold both sides with the same language-neutral ICU rules, then sort by bytes.
    names =
      from r in subquery(records),
        where: r.label != "",
        select: %{
          id: r.id,
          label: r.label,
          name: fragment(~s|lower(? COLLATE "und-x-icu") COLLATE "C"|, r.label),
          term: fragment(~s|lower(?::text COLLATE "und-x-icu") COLLATE "C"|, ^text)
        }

    # strpos treats %, _ and backslash literally, including in the prefix check.
    query =
      from r in subquery(names),
        where: fragment("strpos(?, ?) > 0", r.name, r.term),
        order_by: [
          fragment(
            "CASE WHEN ? = ? THEN 0 WHEN strpos(?, ?) = 1 THEN 1 ELSE 2 END",
            r.name,
            r.term,
            r.name,
            r.term
          ),
          r.name,
          r.id
        ],
        limit: @page_size,
        offset: ^offset,
        select: {r.id, r.label}

    Crm.ReadModels.repo().all(query, log: false)
  end
end
