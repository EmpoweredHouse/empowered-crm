defmodule CrmWeb.IndustriesPanel do
  @moduledoc "Browse the directory and edit a single reviewed version at a time."
  use CrmWeb, :live_component
  alias CrmWeb.Live.IndustrySettings, as: Settings

  def settings_links(assigns) do
    ~H"""
    <nav aria-label="Settings" class="flex flex-wrap gap-4 px-5 pt-4 text-sm">
      <.link href="/settings/accounts">All settings</.link>
      <span aria-current="page" class="font-medium">Industries</span>
      <.link
        :if={Crm.Authorizer.direct?(@actor, "crm.find_reporting_currency")}
        href="/settings/accounts?section=reporting"
      >Reporting currency</.link>
      <.link :if={Crm.Metrics.admin?(@actor)} href="/settings/accounts?section=metrics">Organization metrics</.link>
      <.link :if={CrmWeb.Live.FieldSettings.admin?(@actor)} href="/settings/accounts?section=fields">Custom fields</.link>
    </nav>
    """
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    if Map.has_key?(socket.assigns, :state), do: {:ok, socket}, else: {:ok, reset(socket)}
  end

  defp reset(socket) do
    assign(socket,
      state: Settings.load(socket.assigns.session),
      selected: nil,
      mode: nil,
      key: nil,
      search: "",
      archived: false,
      closed: MapSet.new(),
      error: nil,
      message: nil
    )
  end

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, reset(socket)}
  def handle_event(_, _, %{assigns: %{state: nil}} = socket), do: {:noreply, socket}

  def handle_event("submit", params, socket) do
    a = socket.assigns

    case Settings.submit(a.session, a, params) do
      {:ok, id} ->
        message = %{
          "add" => "Industry added.",
          "rename" => "Industry renamed.",
          "move" => "Branch moved.",
          "archive" => "Branch archived.",
          "restore" => "Industry restored."
        }

        {:noreply,
         assign(reset(socket),
           selected: id,
           archived: a.archived or a.mode == "archive",
           message: message[a.mode]
         )}

      {:error, reason} ->
        state = Settings.load(a.session)

        if state && state.actor == a.state.actor && state.version == a.state.version do
          {:noreply, assign(socket, error: reason, message: nil)}
        else
          {:noreply,
           assign(reset(socket),
             error: "The tree or your access changed. Review the latest version and try again."
           )}
        end
    end
  end

  def handle_event(event, params, socket) do
    case CrmWeb.ContractCall.actor(socket) do
      {:ok, actor} when actor == socket.assigns.state.actor ->
        {:noreply, interact(event, params, assign(socket, error: nil, message: nil))}

      _ ->
        {:noreply, reset(socket)}
    end
  end

  defp interact("filter", %{"q" => q} = params, socket) when is_binary(q) do
    assign(socket, search: q, archived: params["archived"] == "true", mode: nil, selected: nil)
  end

  defp interact("toggle", %{"id" => id}, socket)
       when is_map_key(socket.assigns.state.nodes, id) do
    closed = socket.assigns.closed

    assign(
      socket,
      :closed,
      if(MapSet.member?(closed, id), do: MapSet.delete(closed, id), else: MapSet.put(closed, id))
    )
  end

  defp interact("pick", %{"id" => id}, socket) do
    if socket.assigns.state.nodes[id], do: assign(socket, selected: id, mode: nil), else: socket
  end

  defp interact("cancel", _, socket), do: assign(socket, mode: nil)

  defp interact("edit", %{"op" => op} = params, socket) do
    state = socket.assigns.state
    id = params["id"]
    node = state.nodes[id]
    valid = (op == "add" and is_nil(id)) or (node != nil and node.archived == (op == "restore"))

    if op in state.grants and valid do
      assign(socket, mode: op, selected: id, key: Ecto.UUID.generate())
    else
      socket
    end
  end

  defp interact(_, _, socket), do: socket

  defp rows(a) do
    children =
      a.state.industries
      |> Enum.filter(&(a.archived or not &1.archived))
      |> Enum.sort_by(&String.downcase(&1.name))
      |> Enum.group_by(& &1.parent_id)

    search = String.downcase(String.trim(a.search))
    flatten(children, nil, 0, search, a.closed)
  end

  defp flatten(children, parent, depth, search, closed) do
    Enum.flat_map(Map.get(children, parent, []), fn node ->
      id = node.industry_id
      open = search != "" or not MapSet.member?(closed, id)
      nested = if open, do: flatten(children, id, depth + 1, search, closed), else: []

      if nested != [] or String.contains?(String.downcase(node.name), search) do
        [%{node: node, depth: depth, branch: Map.has_key?(children, id), open: open} | nested]
      else
        []
      end
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id={@id}
      class="mx-auto w-full min-w-0 max-w-6xl p-4 text-sm sm:p-6 [&_button]:cursor-pointer [&_button:focus-visible]:outline-2 [&_button:focus-visible]:outline-offset-2"
    >
      <div class="flex flex-wrap items-center gap-3">
        <div class="min-w-0 flex-1">
          <h1 class="text-[22px] font-medium">Industries</h1>
          <p :if={@state} class="text-fg-secondary">Workspace directory · Version {@state.version}</p>
        </div>
        <button type="button" class="btn btn-sm" phx-click="refresh" phx-target={@myself}>Refresh</button>
        <button
          :if={@state && "add" in @state.grants}
          id="new-industry"
          class="btn bg-[#D0FF6D] text-black"
          phx-click="edit"
          phx-value-op="add"
          phx-target={@myself}
        >New industry</button>
      </div>
      <p :if={!@state} role="alert" class="py-6">
        You need permission to view industries. Check your access and refresh.
      </p>
      <p :if={@message} role="status" class="mt-4 rounded-lg bg-[#d0ff6d]/30 p-3">{@message}</p>
      <p :if={@error && !@mode} role="alert" class="mt-4 text-[#a12f22]">{@error}</p>
      <.directory :if={@state} {assigns} />
    </section>
    """
  end

  defp directory(assigns) do
    assigns =
      assign(assigns,
        rows: rows(assigns),
        node: assigns.state.nodes[assigns.selected],
        grants: assigns.state.grants
      )

    ~H"""
    <p :if={@grants == []} class="mt-3">Read only</p>
    <div class="mt-5 grid min-w-0 items-start gap-4 lg:grid-cols-[minmax(0,480px)_minmax(0,1fr)]">
      <div class="min-w-0 rounded-xl border border-line-faint bg-surface-1 p-3">
        <form
          id="industry-filter"
          phx-change="filter"
          phx-submit="filter"
          phx-target={@myself}
          class="flex flex-wrap items-center gap-3"
        >
          <input
            class="input min-w-0 flex-1 basis-40"
            type="search"
            name="q"
            value={@search}
            aria-label="Search industries"
            placeholder="Search industries"
            phx-debounce="180"
          />
          <label class="flex items-center gap-2"><input
            type="checkbox"
            name="archived"
            value="true"
            checked={@archived}
          /> Show archived</label>
        </form>
        <p :if={@rows == []} class="py-6 text-fg-secondary">
          {if @search == "", do: "No industries to show.", else: "No matching industries."}
        </p>
        <ul aria-label="Industries" class="mt-3 max-h-[45vh] overflow-y-auto p-1 lg:max-h-[65vh]">
          <li
            :for={r <- @rows}
            id={"industry-#{r.node.industry_id}"}
            class={[
              "flex items-center rounded-md",
              r.node.industry_id == @selected && "bg-[#5a8a1a]/10"
            ]}
            style={"padding-inline-start: #{r.depth * 12}px"}
          >
            <button
              :if={r.branch}
              class="size-8 shrink-0"
              phx-target={@myself}
              phx-click="toggle"
              phx-value-id={r.node.industry_id}
              aria-label={"#{if r.open,do: "Collapse",else: "Expand"} #{r.node.name}"}
              aria-expanded={to_string(r.open)}
              disabled={String.trim(@search) != ""}
            >
              <.icon
                name={if r.open, do: "hero-chevron-down", else: "hero-chevron-right"}
                class="size-4"
              />
            </button>
            <button
              phx-click="pick"
              phx-value-id={r.node.industry_id}
              phx-target={@myself}
              aria-pressed={to_string(r.node.industry_id == @selected)}
              class={[
                "min-h-10 min-w-0 flex-1 text-left [overflow-wrap:anywhere]",
                !r.branch && "pl-8"
              ]}
            >
              <span class="sr-only">Level {r.depth+1} </span>{r.node.name}
              <span :if={r.node.archived} class="text-xs text-fg-secondary">Archived</span>
            </button>
            <button
              :if={!r.node.archived and "add" in @grants}
              class="size-9 shrink-0"
              aria-label={"Add under #{r.node.name}"}
              phx-click="edit"
              phx-value-op="add"
              phx-value-id={r.node.industry_id}
              phx-target={@myself}
            ><.icon name="hero-plus" class="size-4" /></button>
          </li>
        </ul>
      </div>
      <section
        id="industry-detail"
        class="min-w-0 space-y-4 rounded-xl border border-line-faint bg-surface-1 p-5 [overflow-wrap:anywhere]"
      >
        <p :if={!@node && !@mode}>Select an industry to see its details.</p>
        <div :if={@node}>
          <p class="text-xs text-fg-secondary">{Settings.path(@state.nodes, @node)}</p>
          <h2 class="mt-2 text-xl font-medium">{@node.name}</h2>
          <p :if={@node.archived}>Archived · Hidden from new choices</p>
        </div>
        <.editor :if={@mode} {assigns} />
        <.actions :if={@node && !@mode} {assigns} />
      </section>
    </div>
    """
  end

  defp actions(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-2">
      <button
        :for={
          {action, label} <- [
            {"rename", "Rename"},
            {"move", "Move"},
            {"add", "Add sub-industry"},
            {"archive", "Archive"},
            {"restore", "Restore"}
          ]
        }
        :if={action in @grants and @node.archived == (action == "restore")}
        class="btn btn-sm"
        phx-click="edit"
        phx-target={@myself}
        phx-value-op={action}
        phx-value-id={@selected}
      >{label}</button>
    </div>
    """
  end

  defp editor(assigns) do
    ~H"""
    <form
      id="industry-editor"
      phx-target={@myself}
      phx-submit="submit"
      class="space-y-4"
      phx-window-keydown="cancel"
      phx-key="escape"
    >
      <input type="hidden" name="key" value={@key} />
      <p :if={@error} role="alert" class="text-[#a12f22]">{@error}</p>
      <label :if={@mode in ["add", "rename"]} class="block">
        {if @mode == "rename",
          do: "Name",
          else: if(@node, do: "Sub-industry name", else: "New industry name")}
        <input
          id="industry-name"
          phx-mounted={JS.focus()}
          class="input mt-2 w-full"
          name="name"
          required
          value={if @mode == "rename", do: @node.name, else: ""}
        />
      </label>
      <div :if={@mode == "move"}>
        <label>
          Parent
          <select class="select mt-2 w-full" name="parent" phx-mounted={JS.focus()}>
            <option value="">Top level</option>
            <option
              :for={{path, id} <- @state.options}
              :if={id != @selected}
              value={id}
              selected={id == @node.parent_id}
            >
              {path}
            </option>
          </select>
        </label>
        <p class="mt-2">All descendants move with this industry, including archived entries.</p>
      </div>
      <div :if={@mode == "archive"} class="space-y-3">
        <h3 class="font-medium" tabindex="-1" phx-mounted={JS.focus()}>Archive {@node.name}?</h3>
        <p>
          These active industries will be hidden from new choices. Existing references remain readable.
        </p>
        <ul class="max-h-48 list-disc overflow-y-auto pl-5">
          <li :for={{n, _} <- Crm.Industries.Tree.subtree(@state.industries, @node)} :if={!n.archived}>
            {Settings.path(@state.nodes, n)}
          </li>
        </ul>
        <p>
          Company and saved view counts are unavailable here. Restore each industry separately, starting with its parent.
        </p>
      </div>
      <p :if={@mode == "restore"} tabindex="-1" phx-mounted={JS.focus()}>
        Restore only {@node.name}. Its children stay archived. Restore its parent first if archived.
      </p>
      <div class="flex flex-wrap gap-2">
        <button type="button" class="btn" phx-click="cancel" phx-target={@myself}>Cancel</button>
        <button
          class={[
            "btn",
            if(@mode == "archive", do: "bg-[#a12f22] text-white", else: "bg-[#D0FF6D] text-black")
          ]}
          phx-disable-with="Saving…"
        >
          {Map.fetch!(
            %{
              "add" => "Save",
              "rename" => "Save name",
              "move" => "Move",
              "archive" => "Confirm archive",
              "restore" => "Restore industry"
            },
            @mode
          )}
        </button>
      </div>
    </form>
    """
  end
end
