defmodule CrmWeb.DirectoryNavigation do
  @moduledoc "Resolves record positions against the current directory, including adjacent pages."
  alias CrmWeb.{Directory, DirectorySnapshots, SavedDirectory, WorkspaceDirectory}
  alias Crm.Bookings.Abv

  @doc false
  @spec page_with_cells(map(), struct(), list()) :: {:ok, map(), map(), term()} | :invalid
  def page_with_cells(a, %{kind: :company, layout: "table"} = c, custom) do
    group = if a.table_group in CrmWeb.CompanyTable.dimensions(c), do: a.table_group
    CrmWeb.CompanyTable.load(a, c, custom, group)
  end

  def page_with_cells(a, c, custom) do
    if not c.trash and Enum.any?(custom, &Map.get(&1, :abv, false)) and
         Crm.Bookings.allowed?(a.actor, "crm.find_company_abv") do
      {result, cut} =
        Abv.page(a.actor, a.booking_cut, fn changed ->
          read_cells(a, if(changed, do: %{c | page: 1}, else: c), custom)
        end)

      with {:ok, page, cells} <- result, do: {:ok, page, cells, cut}
    else
      with {:ok, page, cells} <- read_cells(a, c, custom), do: {:ok, page, cells, nil}
    end
  end

  defp read_cells(a, c, custom) do
    with {:ok, page} <- Directory.load(a.session, a.actor, c) do
      {:ok, page,
       CrmWeb.RecordValues.cells(
         a,
         if(c.trash, do: Enum.reject(custom, &Map.get(&1, :abv, false)), else: custom),
         page.rows
       )}
    end
  end

  @spec current?(map(), map(), struct()) :: boolean()
  def current?(a, %{"view" => _} = params, c) do
    Directory.resolve(a.session, a.actor, a.kind, params) == {:ok, c} and
      match?({:ok, _}, position(a, params))
  end

  def current?(_, _, _), do: true

  # Bind an in-place row activation to the page the member actually saw.
  # A fresh visit with only a preview ID has no referring row.
  @spec row_preview(map(), term()) :: map() | nil
  def row_preview(
        %{params: applied, paused: false, rows: rows} = a,
        {:ok, %{"preview" => id} = params}
      )
      when is_list(rows) do
    with true <- Map.delete(params, "preview") == applied,
         ids = ids(a),
         index when is_integer(index) <- Enum.find_index(ids, &(&1 == id)) do
      ref =
        applied["view"] ||
          DirectorySnapshots.put(a.session, a.actor.subject, %{
            a.controls
            | revision: a.saved.revision
          })

      target(a, ref, ids, index, (a.controls.page - 1) * 25 + index, nil)
    else
      _ -> nil
    end
  end

  def row_preview(_, _), do: nil

  @spec preview_params(map(), String.t(), String.t() | nil) :: {:ok, map()} | :invalid
  def preview_params(_, view, nil), do: {:ok, %{view: view}}
  def preview_params(%{record_links: nil}, view, id), do: {:ok, %{view: view, preview: id}}

  def preview_params(%{record_links: %{current: link}} = a, view, id) do
    with {:ok, %{id: ^id} = position} <- DirectorySnapshots.position(a, link.view, link.focus) do
      focus = DirectorySnapshots.anchor(a, %{position | view: view})
      {:ok, %{view: view, focus: focus, preview: id}}
    else
      _ -> :invalid
    end
  end

  @spec read(map(), struct(), list(), map()) ::
          {:ok, map(), map(), term(), map() | nil} | :invalid
  def read(a, c, fields, params) do
    Crm.ReadModels.consistent(fn ->
      with {:ok, position} <- position(a, params),
           {:ok, page, cells, cut} <- page_with_cells(a, c, fields),
           {:ok, result, values, booking} <-
             locate(a, c, fields, params, position, {page, cells, cut}),
           context = a |> Map.merge(result) |> Map.put(:custom_columns, fields),
           id = a[:directory_id] || (position && result.requested_preview),
           links when links != :invalid <- links(context, id, params) do
        {:ok, result, values, booking, links}
      end
    end)
  end

  defp position(a, %{"focus" => ref, "view" => view} = params) do
    with {:ok, pos} <- DirectorySnapshots.position(a, view, ref),
         true <- Map.get(params, "preview", pos.id) == pos.id do
      {:ok, pos}
    else
      _ -> :invalid
    end
  end

  defp position(_, _), do: {:ok, nil}

  defp locate(a, c, fields, params, pos, {page, cells, cut}) do
    # A changed cut has already restarted the table. Only deliberate record
    # navigation can now seek a verified identity under the new cut.
    preview = params["preview"]
    restart = c.page != page.controls.page
    target = if pos, do: pos.page, else: c.page
    seek = pos != nil or (restart and is_binary(preview))
    traversal = if page[:summary_cut], do: %{summary: page.summary_cut, booking: cut}
    fresh = %{a | summary_cut: page[:summary_cut], booking_cut: cut, paused: false}
    current = {page, cells, cut}

    with {:ok, {found, _, _} = result} <-
           seek(fresh, fields, current, traversal, if(seek, do: target)) do
      ids = ids(found)

      if pos && (is_nil(preview) or preview not in ids),
        do: restore(fresh, fields, result, traversal, pos, ids),
        else: finish(result, nil, preview)
    end
  end

  defp seek(_, _, {page, _, _} = result, _, n) when is_nil(n) or n == page.controls.page,
    do: {:ok, result}

  defp seek(a, fields, {page, _, _}, traversal, n) do
    c = %{page.controls | page: n, traversal: traversal}

    with {:ok, %{controls: ^c} = found, cells, cut} <- page_with_cells(a, c, fields),
         true <- found[:summary_cut] == page[:summary_cut] and cut == a.booking_cut do
      {:ok, {found, cells, cut}}
    else
      _ -> :invalid
    end
  end

  # An edit can move a record across a page boundary. Check the two adjoining
  # pages for identity before falling back to another record at the old position.
  defp restore(a, fields, {page, _, _} = result, traversal, pos, ids) do
    if pos.id in ids do
      finish(result, pos.id, nil)
    else
      with {:ok, prior} <- adjacent(a |> Map.merge(page), pos.page > 1, -1),
           {:ok, following} <- adjacent(a |> Map.merge(page), page.more, 1) do
        survivor(a, fields, result, traversal, pos, {prior, ids, following})
      end
    end
  end

  defp survivor(a, fields, result, traversal, pos, {prior, ids, following}) do
    candidates = [pos.id, pos.next, Enum.at(ids, pos.index), pos.previous]
    match = Enum.find(candidates, &(&1 in ids or &1 in prior or &1 in following))

    cond do
      match in ids ->
        finish(result, match, nil)

      match in following ->
        focus_page(a, fields, result, traversal, pos.page + 1, match)

      match in prior or (ids == [] and pos.page > 1) ->
        focus_page(a, fields, result, traversal, pos.page - 1, match || List.last(prior))

      true ->
        finish(result, List.last(ids) || "heading", nil)
    end
  end

  defp focus_page(a, fields, result, traversal, n, id) do
    with {:ok, {page, _, _} = found} <- seek(a, fields, result, traversal, n) do
      finish(found, if(id in ids(page), do: id, else: "heading"), nil)
    end
  end

  defp finish({page, cells, cut}, focus, preview),
    do: {:ok, Map.merge(page, %{return_focus: focus, requested_preview: preview}), cells, cut}

  defp links(_, nil, _), do: nil

  defp links(a, id, params) do
    rows = ids(a)

    case Enum.find_index(rows, &(&1 == id)) do
      nil -> nil
      index -> neighbors(a, params, rows, index)
    end
  end

  defp neighbors(a, params, rows, index) do
    c = a.controls

    with {:ok, before} <- adjacent(a, index < 2 and c.page > 1, -1),
         {:ok, after_rows} <- adjacent(a, index >= length(rows) - 2 and a.more, 1),
         true <- SavedDirectory.current?(a) and WorkspaceDirectory.current?(a, c),
         {:ok, fields} when fields == a.custom_columns <- WorkspaceDirectory.columns(a, c) do
      ref = Map.fetch!(params, "view")
      all = before ++ rows ++ after_rows
      offset = length(before) + index

      Map.new([previous: -1, current: 0, next: 1], fn {key, delta} ->
        old = if is_map(a[:record_links]), do: a.record_links[key]
        {key, target(a, ref, all, offset + delta, (c.page - 1) * 25 + index + delta, old)}
      end)
    else
      _ -> :invalid
    end
  end

  defp adjacent(_, false, _), do: {:ok, []}

  defp adjacent(a, true, delta) do
    c = a.controls

    with {:ok, page} <- Directory.load(a.session, a.actor, %{c | page: c.page + delta}) do
      {:ok, ids(page)}
    end
  end

  defp target(_, _, _, i, _, _) when i < 0, do: nil

  defp target(a, ref, all, i, absolute, old) do
    if id = Enum.at(all, i) do
      pos = %{
        view: ref,
        revision: a.saved.revision,
        page: div(absolute, 25) + 1,
        index: rem(absolute, 25),
        id: id,
        previous: if(i > 0, do: Enum.at(all, i - 1)),
        next: Enum.at(all, i + 1)
      }

      focus =
        if old && DirectorySnapshots.position(a, ref, old.focus) == {:ok, pos},
          do: old.focus,
          else: DirectorySnapshots.anchor(a, pos)

      query = URI.encode_query(%{view: ref, focus: focus})
      back = a.base <> "?" <> query

      %{
        focus: focus,
        view: ref,
        back: back,
        detail: a.base <> "/" <> URI.encode_www_form(id) <> "?" <> query,
        preview: back <> "&preview=" <> URI.encode_www_form(id)
      }
    end
  end

  defp ids(%{controls: %{kind: :company}, rows: rows}), do: Enum.map(rows, & &1.company_id)
  defp ids(%{rows: rows}), do: Enum.map(rows, & &1.person_id)

  @spec valid_detail?(map(), map(), String.t()) :: boolean()
  def valid_detail?(a, params, id) do
    with {:ok, context, controls, _} <- context(a, params, id),
         true <- Directory.available?(a.actor, controls) do
      SavedDirectory.current?(context)
    else
      _ -> false
    end
  end

  @spec detail(map(), map(), String.t()) :: {:ok, map() | nil} | :invalid
  def detail(a, params, id) do
    with {:ok, a, c, fields} <- context(a, params, id),
         {:ok, _, _, _, links} <- read(a, c, fields, params),
         {:ok, ^fields} <- WorkspaceDirectory.columns(a, c),
         true <- WorkspaceDirectory.current?(a, c) and SavedDirectory.current?(a),
         true <- current?(a, params, c) do
      {:ok, links}
    else
      _ -> :invalid
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> :invalid
  end

  defp context(a, %{"view" => view, "focus" => ref} = params, id) when map_size(params) == 2 do
    with {:ok, data} <- SavedDirectory.read(a),
         a =
           Map.merge(a, %{
             saved: SavedDirectory.menu(data),
             request: {:ok, params},
             paused: false,
             selection: nil,
             table_group: nil,
             summary_cut: nil,
             booking_cut: nil
           }),
         {:ok, %{id: ^id}} <- DirectorySnapshots.position(a, view, ref),
         {:ok, c} <- SavedDirectory.resolve(a, data, params),
         true <- WorkspaceDirectory.current?(a, c),
         {:ok, fields} <- WorkspaceDirectory.columns(a, c) do
      {:ok, a, c, fields}
    else
      _ -> :invalid
    end
  end

  defp context(_, _, _), do: :invalid
end
