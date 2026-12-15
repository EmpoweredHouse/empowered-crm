defmodule CrmWeb.Live.DirectoryList do
  @moduledoc "Shared lifecycle and interaction state of the two directory LiveViews."

  import Phoenix.Component
  import Phoenix.LiveView

  alias Crm.Bookings.Abv

  alias CrmWeb.{
    ContractCall,
    Directory,
    DirectoryControls,
    DirectoryNavigation,
    DirectorySnapshots,
    Navigation,
    SavedDirectory,
    WorkspaceDirectory
  }

  @spec attach(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def attach(%{view: view} = socket) when view in [CrmWeb.CompaniesLive, CrmWeb.PeopleLive] do
    {kind, path} =
      if view == CrmWeb.CompaniesLive, do: {:company, "/companies"}, else: {:person, "/people"}

    if connected?(socket), do: schedule_check()

    socket
    |> attach_hook(:directory_access, :handle_info, &check/2)
    |> assign(
      kind: kind,
      base: path,
      record_links: nil,
      return_focus: nil,
      restart_ref: nil,
      table_group: nil,
      selection: nil,
      custom_columns: [],
      value_cells: %{},
      booking_cut: nil,
      summary_cut: nil,
      directory_totals: [],
      abv_totals: [],
      shared: nil,
      submission: nil,
      shared_error: false,
      saved: nil,
      repair: nil,
      view_error: false,
      paused: false,
      panel: nil,
      draft: nil,
      issue: nil
    )
    |> attach_hook(:directory, :handle_event, &event/3)
  end

  def attach(socket), do: socket

  @spec open(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def open(socket, uri) do
    query = URI.parse(uri).query
    params = Directory.parse(query)

    socket
    |> open_preview(params)
    |> push_event("directory:opened", %{query: if(match?({:ok, _}, params), do: query)})
  end

  # Only an activated row gets an anchor. The client pushes the bound URL once,
  # so a second server patch cannot replace the list or overtake a pending Back.
  defp open_preview(
         %{assigns: %{bound_row: %{focus: focus} = link}} = socket,
         {:ok, %{"focus" => focus}} = params
       ) do
    socket
    |> assign(record_links: %{current: link})
    |> open_request(params)
  end

  # A plain in-place patch can still arrive without the hook. A fresh visit
  # has no applied rows, so a direct preview stays independent.
  defp open_preview(socket, params) do
    case DirectoryNavigation.row_preview(socket.assigns, params) do
      nil ->
        open_request(socket, params)

      link ->
        socket
        |> assign(record_links: %{current: link})
        |> open_request(Directory.parse(URI.parse(link.preview).query))
    end
  end

  defp open_request(socket, params) do
    ref = socket.assigns.restart_ref
    origin = selection_origin(socket.assigns, params)

    socket =
      assign(socket, bound_row: nil, request: params, restart_ref: nil, selection_origin: origin)

    socket =
      if returning?(params), do: assign(socket, table_group: nil, selection: nil), else: socket

    if is_binary(ref) and params == {:ok, %{"view" => ref}},
      do: refresh_table(socket),
      else: reload(socket)
  end

  # A valid in-place step can introduce a snapshot for a bare or private
  # directory. Keep the selection scope only for that same view.
  defp selection_origin(
         %{record_links: %{current: %{view: view}}} = a,
         {:ok, %{"view" => view, "focus" => _, "preview" => _}}
       ),
       do: a.selection_origin

  defp selection_origin(%{preview_id: id, params: p} = a, {:ok, p}) when is_binary(id),
    do: a.selection_origin

  defp selection_origin(_, {:ok, params}), do: Map.drop(params, ["preview", "focus"])
  defp selection_origin(_, _), do: nil

  defp returning?({:ok, %{"focus" => _} = params}), do: not Map.has_key?(params, "preview")
  defp returning?(_), do: false

  @spec reload(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def reload(socket) do
    a = socket.assigns

    with {:ok, actor} <- fresh(socket),
         {:ok, data} <- SavedDirectory.read(%{a | actor: actor}) do
      socket
      |> identity(actor)
      |> assign(saved: SavedDirectory.menu(data), repair: nil, view_error: false)
      |> load_page(data, a.paused or actor != a.actor)
    else
      {:unreadable, revision} -> unreadable(socket, revision)
      _ -> pause(socket)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> pause(socket)
  end

  defp unreadable(%{assigns: %{saved: %{temporary: true, revision: revision}}} = socket, revision) do
    load_page(socket, socket.assigns.saved, socket.assigns.paused)
  end

  defp unreadable(socket, revision) do
    socket
    |> assign(saved: %{temporary: false, revision: revision})
    |> paused_menu(nil)
  end

  defp load_page(socket, data, refresh) do
    a = socket.assigns
    actor = a.actor

    with {:ok, params} <- a.request,
         {:ok, c} <- SavedDirectory.resolve(a, data, params),
         true <- WorkspaceDirectory.current?(a, c),
         {:ok, custom} <- WorkspaceDirectory.columns(a, c),
         {:ok, page, cells, cut, links} <- DirectoryNavigation.read(a, c, custom, params),
         true <- DirectoryNavigation.current?(a, params, c),
         {:ok, ^custom} <- WorkspaceDirectory.columns(a, c),
         true <- WorkspaceDirectory.current?(a, c),
         true <- SavedDirectory.current?(a) do
      socket
      |> refresh_favorites(refresh)
      |> assign(
        summary_cut: nil,
        directory_totals: [],
        abv_totals: [],
        table_group: nil,
        selection: nil,
        main_contacts: nil,
        table_fields: custom
      )
      |> assign(page)
      |> assign(
        custom_columns: custom,
        value_cells: cells,
        booking_cut: cut,
        shared: if(c.workspace, do: WorkspaceDirectory.menu(%{a | custom_columns: custom}, 1)),
        submission: nil,
        shared_error: false,
        source_controls: c,
        record_links: links,
        params: list_params(a, params, c, page.controls),
        paused: false,
        search_error: false,
        lookup_error: false,
        trash: c.trash,
        adding: a.adding and not c.trash and Navigation.for_view(actor, socket.view).can_create?,
        panel: if(a.panel == "fields" and a.controls.columns != c.columns, do: "fields"),
        draft: nil,
        issue: nil
      )
      |> socket.view.preview(page.requested_preview)
      |> confirm_viewer(actor)
      |> reconcile_url(params, c.page)
    else
      :repair -> paused_menu(socket, data.selected)
      _ -> paused_menu(socket, nil)
    end
  end

  defp list_params(_, params, c, c), do: Map.take(params, ~w(view trash))

  defp list_params(a, _, _, controls),
    do: %{
      "view" =>
        DirectorySnapshots.put(a.session, a.actor.subject, %{
          controls
          | revision: a.saved.revision
        })
    }

  defp reconcile_url(
         %{assigns: %{paused: false, preview_id: nil}} = socket,
         %{"focus" => _, "preview" => _} = params,
         _
       ) do
    path = socket.assigns.base <> "?" <> URI.encode_query(Map.delete(params, "preview"))
    if connected?(socket), do: push_patch(socket, to: path, replace: true), else: socket
  end

  defp reconcile_url(socket, %{"focus" => _}, _), do: socket
  defp reconcile_url(socket, _, page), do: restart_url(socket, page)

  defp restart_url(%{assigns: %{paused: false, controls: %{page: 1} = c}} = socket, page)
       when page > 1,
       do: patch(socket, c, nil, true)

  defp restart_url(socket, _), do: socket

  defp confirm_viewer(socket, actor) do
    if fresh(socket) == {:ok, actor}, do: socket, else: pause(socket)
  end

  defp paused_menu(socket, repair) do
    a = socket.assigns
    cleared = pause(socket)

    if SavedDirectory.current?(a),
      do: assign(cleared, saved: a.saved, repair: repair),
      else: cleared
  end

  defp fresh(socket) do
    subject = socket.assigns.actor.subject

    case ContractCall.actor(socket) do
      {:ok, %{subject: ^subject} = actor} -> {:ok, actor}
      _ -> :invalid
    end
  end

  defp identity(socket, actor),
    do: assign(socket, actor: actor, navigation: Navigation.for_view(actor, socket.view))

  defp refresh_favorites(socket, true), do: CrmWeb.Live.SignedIn.load_favorites(socket)
  defp refresh_favorites(socket, false), do: socket

  defp pause(socket) do
    a = socket.assigns

    socket =
      case fresh(socket) do
        {:ok, actor} ->
          socket |> identity(actor) |> refresh_favorites(actor != a.actor) |> assign(palette: nil)

        _ ->
          assign(socket,
            navigation: %{links: [], can_create?: false},
            favorites: [],
            palette: nil
          )
      end

    opts = DirectoryControls.options(a.kind, false)

    socket
    |> assign(
      shared: nil,
      submission: nil,
      shared_error: false,
      saved: nil,
      repair: nil,
      view_error: false,
      paused: true,
      record_links: nil,
      return_focus: nil,
      search_error: false,
      lookup_error: false,
      custom_columns: [],
      value_cells: %{},
      booking_cut: nil,
      summary_cut: nil,
      directory_totals: [],
      abv_totals: [],
      table_group: nil,
      selection: nil,
      main_contacts: nil,
      table_fields: [],
      rows: [],
      qualifications: %{},
      calendar: nil,
      more: false,
      opts: opts,
      companies: %{},
      choices: [],
      lookup: "",
      lookup_page: 1,
      params: %{},
      trash: false,
      draft: nil,
      panel: nil,
      issue: nil,
      controls: DirectoryControls.default(a.kind, opts),
      adding: a.adding and socket.assigns.navigation.can_create?
    )
    |> socket.view.preview(nil)
  end

  defp schedule_check, do: Process.send_after(self(), :directory_access, :timer.seconds(30))

  defp check(:directory_access, %{assigns: %{preview_id: id}} = socket) when is_binary(id) do
    schedule_check()

    {:halt,
     if(valid?(socket) and preview_current?(socket.assigns),
       do: refresh_table(socket),
       else: invalidate(socket)
     )}
  end

  defp check(:directory_access, %{assigns: %{summary_cut: cut}} = socket) when not is_nil(cut) do
    schedule_check()
    {:halt, update_table(socket, :timer)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:halt, pause(socket)}
  end

  defp check(:directory_access, %{assigns: %{booking_cut: cut}} = socket) when not is_nil(cut) do
    schedule_check()
    {:halt, reload(socket)}
  end

  defp check(:directory_access, socket) do
    schedule_check()
    {:halt, if(valid?(socket), do: refresh_shared(socket), else: invalidate(socket))}
  end

  defp check(_, socket), do: {:cont, socket}

  defp preview_current?(%{record_links: %{current: link}} = a) do
    match?({:ok, _}, DirectorySnapshots.fetch(a.session, a.actor.subject, a.kind, link.view)) and
      match?({:ok, _}, DirectorySnapshots.position(a, link.view, link.focus))
  end

  defp preview_current?(_), do: true

  defp clear_changed_explanation(
         %{assigns: %{explanation: %{id: id, cut: cut}, booking_cut: booking}} = socket,
         page,
         booking
       ) do
    if page.summary_cut == cut and Enum.any?(page.rows, &(&1.company_id == id)),
      do: socket,
      else: assign(socket, explanation: nil)
  end

  defp clear_changed_explanation(socket, _, _), do: assign(socket, explanation: nil)

  # Validate the original page reference before the read can reset pagination.
  # Only editor input can accompany a restart. Writes never enter this path.
  defp update_table(socket, interaction) do
    a = socket.assigns

    with true <- valid?(socket),
         {:ok, page, cells, booking} <-
           DirectoryNavigation.page_with_cells(a, a.controls, a.custom_columns),
         true <- valid?(socket) do
      socket
      |> clear_changed_explanation(page, booking)
      |> assign(page)
      |> assign(value_cells: cells, booking_cut: booking)
      |> refresh_menu()
      |> finish_table(interaction, a.controls.page)
    else
      _ -> refresh_table(socket)
    end
  end

  defp finish_table(%{assigns: %{paused: true}} = socket, _, _), do: socket

  defp finish_table(socket, :navigation, _), do: socket

  defp finish_table(socket, :timer, page), do: restart_url(socket, page)

  defp finish_table(socket, {:select, params}, page) do
    socket
    |> assign(selection: CrmWeb.CompanyTable.select(socket.assigns, params))
    |> restart_url(page)
  end

  defp finish_table(socket, {action, params}, page) do
    updated = change(action, params, socket, socket.assigns.controls)

    if action == "apply" and is_nil(updated.assigns.issue),
      do: updated,
      else: restart_url(updated, page)
  end

  # Only a background reload or its own page-one patch can carry an editor forward.
  defp refresh_table(socket) do
    old = socket.assigns
    updated = reload(socket)
    a = updated.assigns

    if old.panel == "filters" and not a.paused and old.saved.revision == a.saved.revision and
         Map.drop(old.controls, [:page, :traversal]) == Map.drop(a.controls, [:page, :traversal]) and
         Enum.all?(DirectoryControls.nodes(old.draft), &available?(&1, a.opts)) do
      assign(updated, panel: "filters", draft: old.draft, issue: old.issue)
    else
      updated
    end
  end

  defp available?(%{field: "industry_id", value: id}, opts) when id != "",
    do: "industry_id" in opts.fields and Enum.any?(opts.industries, &(elem(&1, 1) == id))

  defp available?(%{field: field}, opts), do: field in opts.fields
  defp available?(%{children: _}, _), do: true

  defp refresh_shared(%{assigns: %{booking_cut: cut}} = socket) when not is_nil(cut),
    do: reload(socket)

  defp refresh_shared(%{assigns: %{shared: nil}} = socket), do: socket

  defp refresh_shared(socket) do
    a = socket.assigns

    fields =
      if a.trash,
        do: Enum.reject(a.custom_columns, &Map.get(&1, :abv, false)),
        else: a.custom_columns

    socket |> assign(value_cells: CrmWeb.RecordValues.cells(a, fields, a.rows)) |> refresh_menu()
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> pause(socket)
  end

  defp refresh_menu(%{assigns: %{shared: nil}} = socket), do: socket

  defp refresh_menu(socket) do
    a = socket.assigns
    socket = assign(socket, shared: WorkspaceDirectory.field_page(a, a.shared.cursor))

    if a.submission && WorkspaceDirectory.recover(a, a.submission.token) != {:ok, a.submission},
      do: assign(socket, submission: nil, shared_error: true),
      else: socket
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> pause(socket)
  end

  defp event("directory:bind", %{"query" => query}, socket) when is_binary(query) do
    with true <- valid?(socket),
         %{} = link <- DirectoryNavigation.row_preview(socket.assigns, Directory.parse(query)) do
      {:halt, %{to: link.preview}, assign(socket, bound_row: link)}
    else
      _ -> {:halt, %{}, invalidate(socket)}
    end
  end

  defp event(event, params, socket) do
    a = socket.assigns

    cond do
      a.booking_cut != nil and fresh(socket) != {:ok, a.actor} ->
        {:halt, pause(socket)}

      event == "company-select" and not is_nil(a.selection) ->
        {:halt, update_table(socket, {:select, params})}

      # Explain is a read. Resolve the row and its visible metric against the refreshed table.
      event == "explain" and not is_nil(a.summary_cut) ->
        refreshed = update_table(socket, :timer)
        if refreshed.assigns.paused, do: {:halt, refreshed}, else: route(event, params, refreshed)

      # Grouping already validates the view and loads a fresh page one through its patch.
      event == "company-group" ->
        route(event, params, socket)

      a.booking_cut != nil and Abv.stale?(a.actor, a.booking_cut) ->
        {:halt, stale_event(socket, event, params)}

      true ->
        route(event, params, socket)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:halt, pause(socket)}
  end

  defp stale_event(
         %{assigns: %{summary_cut: cut, panel: "filters"}} = socket,
         "directory:" <> action,
         params
       )
       when not is_nil(cut) and action in ~w(edit apply cancel group rule remove),
       do: update_table(socket, {action, params})

  defp stale_event(socket, "directory:" <> action, params)
       when action in ~w(search sort header trash clear layout month column panel) do
    # Refresh the read first. Only the requested action may issue a patch.
    fresh = update_table(socket, :navigation)

    if fresh.assigns.paused || fresh.redirected do
      fresh
    else
      result = change(action, params, fresh, fresh.assigns.controls)
      if result.redirected, do: result, else: restart_url(result, socket.assigns.controls.page)
    end
  end

  defp stale_event(socket, _, _), do: refresh_table(socket)

  defp route(
         "directory-default",
         _,
         %{assigns: %{paused: true, saved: %{temporary: false} = saved}} = socket
       ) do
    {:halt,
     socket |> assign(saved: %{saved | temporary: true}) |> push_patch(to: socket.assigns.base)}
  end

  defp route("directory-default", _, socket), do: {:halt, socket}

  defp route("directory-retry", _, %{assigns: %{saved: %{temporary: true}}} = socket) do
    {:halt, socket |> assign(saved: nil) |> push_patch(to: socket.assigns.base)}
  end

  defp route(
         "directory-reset",
         _,
         %{assigns: %{paused: true, request: {:ok, %{"view" => _}}}} = socket
       ),
       do: {:halt, push_patch(socket, to: socket.assigns.base)}

  defp route("directory-reset", _, %{assigns: %{controls: %{workspace: %{}}}} = socket),
    do: {:halt, push_patch(socket, to: socket.assigns.base)}

  defp route("directory-reset", _, %{assigns: %{saved: %{selected: id}}} = socket)
       when is_binary(id),
       do: event("views:all", %{}, socket)

  defp route("directory-reset", _, socket),
    do: {:halt, push_patch(socket, to: socket.assigns.base)}

  defp route("directory-retry", _, socket), do: {:halt, reload(socket)}

  defp route(event, params, socket) do
    if valid?(socket), do: dispatch(event, params, socket), else: {:halt, invalidate(socket)}
  end

  defp invalidate(%{assigns: %{saved: nil}} = socket), do: pause(socket)

  defp invalidate(socket) do
    paused_menu(socket, nil)
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> pause(socket)
  end

  defp valid?(socket) do
    a = socket.assigns

    fresh(socket) == {:ok, a.actor} and
      (is_nil(a.saved) or SavedDirectory.current?(a)) and (a.paused or current?(a, a.actor))
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> false
  end

  defp current?(a, actor) do
    {:ok, params} = a.request

    DirectoryNavigation.current?(a, params, a.source_controls) and
      Directory.options(a.kind, actor) == a.opts and WorkspaceDirectory.current?(a, a.controls) and
      WorkspaceDirectory.columns(a, a.controls) == {:ok, a.custom_columns}
  end

  defp dispatch("company-select", _, socket), do: {:halt, socket}

  defp dispatch(
         "company-group",
         %{"dimension" => dimension},
         %{assigns: %{selection: %{}, controls: c}} = socket
       ) do
    group = Enum.find(CrmWeb.CompanyTable.dimensions(c), &(to_string(&1) == dimension))

    if dimension == "" or not is_nil(group) do
      {:halt,
       socket
       |> assign(table_group: group, selection: nil, explanation: nil)
       |> patch(%{c | page: 1})}
    else
      {:halt, socket}
    end
  end

  defp dispatch("company-group", _, socket), do: {:halt, socket}

  defp dispatch("workspace:" <> action, params, socket) do
    {:halt, workspace(action, params, socket)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:halt, pause(socket)}
  end

  defp dispatch("views:" <> action, params, socket) do
    {:halt, view_event(action, params, socket)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:halt, pause(socket)}
  end

  defp dispatch("directory:" <> action, params, socket) do
    a = socket.assigns
    {:halt, if(a.paused, do: socket, else: change(action, params, socket, a.controls))}
  end

  defp dispatch("add", %{"person" => %{"company_id" => id}}, socket) when id not in ["", nil] do
    a = socket.assigns

    if a.opts.picker and Enum.any?(a.choices, &(elem(&1, 1) == id)) and
         match?(
           %{deleted_at: nil},
           ContractCall.row(socket, "crm.find_company", %{company_id: id})
         ),
       do: {:cont, socket},
       else: {:halt, pause(socket)}
  end

  defp dispatch(event, %{"id" => id}, socket) when event in ~w(restore destroy) do
    a = socket.assigns
    field = if a.kind == :company, do: :company_id, else: :person_id

    if a.trash and Enum.any?(a.rows, &(Map.fetch!(&1, field) == id)),
      do: {:cont, socket},
      else: {:halt, pause(socket)}
  end

  defp dispatch(_, _, socket), do: {:cont, socket}

  defp workspace("menu", _, socket) do
    a = socket.assigns

    assign(socket,
      shared: if(is_nil(a.shared), do: WorkspaceDirectory.menu(a, 1)),
      submission: nil,
      shared_error: false
    )
  end

  defp workspace("page", %{"step" => step}, %{assigns: %{shared: %{page: page}}} = socket)
       when step in ["1", "-1"] do
    next = page + String.to_integer(step)

    if next in 1..1000,
      do:
        assign(socket,
          shared: WorkspaceDirectory.view_page(socket.assigns, next),
          submission: nil
        ),
      else: socket
  end

  defp workspace("fields", %{"cursor" => cursor}, %{assigns: %{shared: %{} = menu}} = socket)
       when is_binary(cursor) and (cursor == "start" or cursor == menu.next_cursor) do
    assign(socket, shared: WorkspaceDirectory.field_page(socket.assigns, cursor), submission: nil)
  end

  defp workspace("field", %{"id" => id}, %{assigns: %{shared: %{fields: fields} = menu}} = socket) do
    if Enum.any?(fields ++ menu.pinned, &(&1.field_id == id)) do
      ids = if id in menu.selected, do: List.delete(menu.selected, id), else: [id | menu.selected]

      assign(socket, shared: %{menu | selected: ids}, submission: nil, shared_error: false)
      |> refresh_shared()
    else
      invalidate(socket)
    end
  end

  defp workspace("open", %{"id" => id, "revision" => rev}, socket) when is_binary(id),
    do: open_shared(socket, id, rev)

  defp workspace("cancel", _, socket), do: assign(socket, submission: nil, shared_error: false)

  defp workspace("recover", %{"submission" => token}, socket) do
    a = socket.assigns

    case WorkspaceDirectory.recover(a, token) do
      {:ok, submission} ->
        assign(socket,
          shared: WorkspaceDirectory.recovered_menu(a, submission),
          submission: submission
        )

      _ ->
        invalidate(socket)
    end
  end

  defp workspace(
         "confirm",
         %{"submission" => token},
         %{assigns: %{submission: %{token: token}}} = socket
       ) do
    case WorkspaceDirectory.submit(socket.assigns, token) do
      :withdrawn ->
        socket
        |> pause()
        |> put_flash(:info, "Workspace view withdrawn.")
        |> push_patch(to: socket.assigns.base)

      {:ok, id, rev} ->
        open_shared(socket, id, rev)

      _ ->
        if valid?(socket),
          do: refresh_shared(assign(socket, shared_error: true)),
          else: invalidate(socket)
    end
  end

  defp workspace(op, params, %{assigns: %{shared: %{}}} = socket)
       when op in ~w(publish revise withdraw) do
    socket = refresh_shared(socket)

    case WorkspaceDirectory.prepare(socket.assigns, op, params) do
      {:ok, submission} -> assign(socket, submission: submission, shared_error: false)
      _ -> assign(socket, submission: nil, shared_error: true)
    end
  end

  defp workspace(_, _, socket), do: invalidate(socket)

  defp open_shared(socket, id, rev) do
    case WorkspaceDirectory.open(socket.assigns, id, rev) do
      {:ok, c} -> patch(assign(socket, :opts, Directory.options(c.kind, socket.assigns.actor)), c)
      _ -> invalidate(socket)
    end
  end

  defp view_event(_, _, %{assigns: %{saved: saved}} = socket)
       when is_nil(saved) or is_map_key(saved, :temporary), do: socket

  defp view_event("cancel", _, socket),
    do: assign(socket, repair: nil, panel: nil, view_error: false)

  defp view_event(action, _, socket) when action in ~w(new update delete) do
    a = socket.assigns

    allowed =
      case action do
        "new" -> not a.paused and is_nil(a.draft)
        "update" -> not is_nil(a.controls.revision) and is_nil(a.draft)
        "delete" -> not is_nil(a.saved.selected) and (a.paused or not is_nil(a.controls.revision))
      end

    if allowed,
      do: assign(socket, panel: action, draft: nil, view_error: false),
      else: socket
  end

  defp view_event(action, params, socket) do
    case SavedDirectory.change(socket.assigns, action, params) do
      :ok -> push_patch(socket, to: socket.assigns.base)
      :repair -> paused_menu(socket, params["id"])
      :calendar_unavailable -> paused_menu(socket, nil)
      _ -> if valid?(socket), do: assign(socket, view_error: true), else: pause(socket)
    end
  end

  defp change("layout", %{"layout" => layout} = params, socket, c) do
    month = if layout == "calendar", do: c.month || Date.beginning_of_month(Date.utc_today())

    next = %{
      c
      | layout: layout,
        grouping: params["grouping"],
        date_field: params["date_field"],
        month: month
    }

    patch(socket, next, socket.assigns.preview_id)
  end

  defp change("month", %{"step" => step}, socket, %{layout: "calendar"} = c)
       when step in ["-1", "1"] and not (step == "-1" and c.month == ~D[0001-01-01]) and
              not (step == "1" and c.month == ~D[9999-12-01]) do
    month = Date.shift(c.month, month: String.to_integer(step))
    patch(socket, %{c | month: month}, socket.assigns.preview_id)
  end

  defp change("search", %{"q" => q}, socket, c) when byte_size(q) <= 128,
    do: patch(socket, %{c | q: q, page: 1})

  defp change("search", %{"q" => q}, socket, _) when is_binary(q),
    do: assign(socket, search_error: true)

  defp change("trash", _, socket, c), do: patch(socket, %{c | trash: !c.trash, page: 1})

  defp change("sort", %{"sort" => sort, "dir" => dir}, socket, c),
    do: patch(socket, %{c | sort: sort, dir: dir, page: 1})

  defp change("header", %{"column" => sort}, socket, c) do
    dir = if c.sort == sort and c.dir == "asc", do: "desc", else: "asc"
    patch(socket, %{c | sort: sort, dir: dir, page: 1})
  end

  defp change("next", _, socket, c) when socket.assigns.more,
    do: patch(socket, %{c | page: c.page + 1})

  defp change("previous", _, socket, c) when c.page > 1,
    do: patch(socket, %{c | page: c.page - 1})

  defp change("panel", %{"panel" => panel}, socket, c) when panel in ~w(filters fields company) do
    panel = if socket.assigns.panel != panel, do: panel
    draft = if panel == "filters", do: c.filter || DirectoryControls.group(socket.assigns.opts)
    assign(socket, panel: panel, draft: draft, issue: nil)
  end

  defp change("cancel", _, socket, _), do: assign(socket, panel: nil, draft: nil, issue: nil)

  defp change("column", %{"column" => key}, socket, c) when key != "name" do
    columns = if key in c.columns, do: List.delete(c.columns, key), else: [key | c.columns]
    patch(socket, %{c | columns: columns})
  end

  defp change("company", %{"company" => id}, socket, c) when is_binary(id),
    do: patch(socket, %{c | company: if(id != "", do: id), page: 1})

  defp change("lookup", %{"term" => term}, socket, _) when byte_size(term) > 128,
    do: assign(socket, lookup_error: true)

  defp change("lookup", %{"term" => term}, socket, _) when is_binary(term),
    do: lookup(socket, term, 1)

  defp change("browse", %{"step" => step}, socket, _) when step in ["1", "-1"],
    do:
      lookup(socket, socket.assigns.lookup, socket.assigns.lookup_page + String.to_integer(step))

  defp change("clear", _, socket, c), do: patch(socket, %{c | filter: nil, page: 1})

  defp change(action, %{"id" => id}, socket, _)
       when action in ~w(group rule remove) and is_map(socket.assigns.draft) do
    a = socket.assigns
    tree = DirectoryControls.edit(a.draft, id, action, a.opts) || DirectoryControls.group(a.opts)

    if length(DirectoryControls.nodes(tree)) <= 64,
      do: assign(socket, draft: tree, issue: nil),
      else: assign(socket, issue: "Use at most 64 rules and groups.")
  end

  defp change(action, %{"filter" => attrs}, socket, c)
       when action in ~w(edit apply) and is_map(socket.assigns.draft) do
    case DirectoryControls.update(socket.assigns.draft, attrs, socket.assigns.opts) do
      {:ok, tree} when action == "edit" -> assign(socket, draft: tree, issue: nil)
      {:ok, tree} -> apply_filter(socket, %{c | filter: tree, page: 1})
      _ -> assign(socket, issue: "Check each field, operator and value (up to 256 bytes).")
    end
  end

  defp change(_, _, socket, _), do: pause(socket)

  defp lookup(socket, term, page) do
    a = socket.assigns

    with true <- a.opts.picker,
         {:ok, choices} <- Directory.choices(a.actor, a.opts, term, page),
         true <- valid?(socket) do
      selected =
        for tree <- [a.draft, a.controls.filter],
            %{field: "company_id", value: id} <- DirectoryControls.nodes(tree),
            do: id

      retained =
        Map.take(
          a.companies,
          selected ++ [a.controls.company | Enum.map(a.rows, & &1.company_id)]
        )

      labels = Map.merge(retained, Map.new(choices, fn {label, id} -> {id, label} end))

      assign(socket,
        lookup_error: false,
        choices: choices,
        lookup: term,
        lookup_page: page,
        companies: labels
      )
    else
      _ -> pause(socket)
    end
  end

  defp apply_filter(socket, c) do
    case DirectoryControls.query(c, socket.assigns.opts) do
      {:ok, _} ->
        patch(socket, c)

      _ ->
        assign(socket,
          draft: c.filter,
          issue: "Check every value, currency and group. Use up to five levels and 4 KB."
        )
    end
  end

  defp patch(socket, c, preview \\ nil, restart \\ false) do
    a = socket.assigns

    case DirectoryControls.query(c, a.opts) do
      {:ok, _} ->
        traversal =
          if c.kind == :company and c.layout == "table" and c.page > 1,
            do: %{summary: a.summary_cut, booking: a.booking_cut}

        ref = DirectorySnapshots.put(a.session, a.actor.subject, %{c | traversal: traversal})
        patch_view(socket, ref, preview, restart)

      _ ->
        pause(socket)
    end
  end

  defp patch_view(socket, ref, preview, restart) do
    case DirectoryNavigation.preview_params(socket.assigns, ref, preview) do
      {:ok, params} ->
        socket = assign(socket, :restart_ref, if(restart, do: ref))
        push_patch(socket, to: socket.assigns.base <> "?" <> URI.encode_query(params))

      :invalid ->
        pause(socket)
    end
  end
end
