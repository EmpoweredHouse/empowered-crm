defmodule CrmWeb.Live.DirectoryRecord do
  @moduledoc "The optional directory context of an independently readable record."
  use CrmWeb, :html
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, push_navigate: 2]
  alias CrmWeb.{ContractCall, Directory, DirectoryNavigation, Navigation}

  @spec attach(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def attach(socket, kind, id) do
    if connected?(socket), do: schedule()

    socket
    |> assign(
      record_denied: false,
      kind: kind,
      directory_id: id,
      base: if(kind == :person, do: ~p"/people", else: ~p"/companies")
    )
    |> attach_hook(:directory_record, :handle_event, &event/3)
    |> attach_hook(:directory_record, :handle_info, &tick/2)
  end

  defp schedule, do: Process.send_after(self(), :directory_access, 30_000)

  @spec destroyed(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def destroyed(socket) do
    a = socket.assigns
    path = if a.directory_request == {:ok, %{}}, do: a.base <> "?trash=true", else: return_path(a)
    push_navigate(socket, to: path)
  end

  @spec open(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def open(socket, uri) do
    request = Directory.parse(URI.parse(uri).query)
    socket = assign(socket, directory_request: request)
    a = socket.assigns
    if a[a.kind], do: refresh(socket), else: push_navigate(socket, to: return_path(a))
  end

  defp return_path(%{directory_request: {:ok, %{"focus" => _, "view" => _} = p}} = a)
       when map_size(p) == 2, do: a.base <> "?" <> URI.encode_query(p)

  defp return_path(%{directory_request: {:ok, p}} = a) when map_size(p) == 0, do: a.base
  defp return_path(a), do: a.base <> "?view=invalid"

  defp tick(:directory_access, socket) do
    schedule()
    {:halt, verify(socket, true)}
  end

  defp tick(_, socket), do: {:cont, socket}

  defp event(event, _, socket) do
    checked = verify(socket, event == "directory-retry")

    if checked.assigns.record_denied || event == "directory-retry",
      do: {:halt, checked},
      else: {:cont, checked}
  end

  defp verify(%{assigns: %{record_denied: true}} = socket, _), do: socket

  defp verify(socket, reload) do
    a = socket.assigns

    {query, key} =
      if a.kind == :company,
        do: {"crm.find_company", :company_id},
        else: {"crm.find_person", :person_id}

    id = a.directory_id

    with {:ok, actor} <- ContractCall.actor(socket),
         true <- same_record_access?(actor, a.actor),
         %{^key => ^id} <- ContractCall.row(actor, query, %{key => id}) do
      socket |> renew(actor) |> check_links(reload, a.directory_request)
    else
      _ -> unavailable(socket)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> unavailable(socket)
  end

  # Only paging grants are independent of the record and its open forms.
  @pages MapSet.new(~w(crm.page_companies crm.page_people))
  defp same_record_access?(actor, actor), do: true

  defp same_record_access?(actor, old) do
    %{old | capabilities: actor.capabilities} == actor and
      MapSet.difference(old.capabilities, @pages) == MapSet.difference(actor.capabilities, @pages)
  end

  defp renew(%{assigns: %{actor: actor}} = socket, actor), do: socket

  defp renew(socket, actor) do
    assign(socket,
      actor: actor,
      panel_actor: actor,
      navigation: Navigation.for_view(actor, socket.view),
      palette: nil
    )
  end

  defp can_page?(%{kind: :company, actor: actor}),
    do: Crm.Authorizer.direct?(actor, "crm.page_companies")

  defp can_page?(%{kind: :person, actor: actor}),
    do: Crm.Authorizer.direct?(actor, "crm.page_people")

  defp check_links(socket, reload, request) do
    if can_page?(socket.assigns),
      do: validate_links(socket, reload, request),
      else: without_list(socket)
  end

  defp without_list(socket), do: assign(socket, record_links: nil, directory_back: nil)

  defp validate_links(socket, true, _), do: refresh(socket)
  defp validate_links(socket, _, {:ok, params}) when map_size(params) == 0, do: refresh(socket)

  defp validate_links(socket, _, {:ok, params}) do
    a = socket.assigns

    if DirectoryNavigation.valid_detail?(a, params, a.directory_id),
      do: socket,
      else: assign(socket, record_links: :invalid, directory_back: nil)
  end

  defp validate_links(socket, _, _),
    do: assign(socket, record_links: :invalid, directory_back: nil)

  defp unavailable(socket) do
    assign(socket,
      record_denied: true,
      record_links: nil,
      directory_back: nil,
      page_title: "Record unavailable"
    )
  end

  @spec refresh(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def refresh(%{assigns: %{kind: :company, company: nil}} = socket), do: unavailable(socket)
  def refresh(%{assigns: %{kind: :person, person: nil}} = socket), do: unavailable(socket)

  def refresh(socket) do
    if can_page?(socket.assigns), do: load_links(socket), else: without_list(socket)
  end

  defp load_links(%{assigns: %{directory_request: {:ok, params}}} = socket)
       when map_size(params) == 0,
       do: assign(socket, record_links: nil, directory_back: permitted_list(socket.assigns))

  defp load_links(socket) do
    a = socket.assigns

    with {:ok, params} <- a.directory_request,
         {:ok, links} <- DirectoryNavigation.detail(a, params, a.directory_id) do
      assign(socket, record_links: links, directory_back: return_path(a))
    else
      _ -> assign(socket, record_links: :invalid, directory_back: nil)
    end
  end

  defp permitted_list(a) do
    if Enum.any?(a.navigation.links, &(&1.path == a.base)), do: a.base
  end

  @spec related(Phoenix.LiveView.Socket.t(), String.t(), map()) :: list() | :unavailable | nil
  def related(socket, name, params) do
    with {:ok, actor} when actor == socket.assigns.actor <- ContractCall.actor(socket),
         true <- ContractCall.can?(actor, name),
         {:ok, rows} when is_list(rows) <- CrmWeb.RecordQuery.current().read(actor, name, params) do
      rows
    else
      false -> nil
      {:error, reason} when reason in [:missing_capability, :outside_scope] -> nil
      _ -> :unavailable
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> :unavailable
  end

  @spec denied(map()) :: Phoenix.LiveView.Rendered.t()
  def denied(assigns) do
    ~H"""
    <main id="record-tabs" class="p-6">
      <div id={"tab-panel-#{@tab}"} role="status">
        Record unavailable. <.link href="/auth/ehos/sign-in" class="underline">Sign in again</.link>
      </div>
    </main>
    """
  end

  attr :links, :any, required: true
  attr :preview, :boolean, default: false
  attr :base, :string, required: true

  @spec controls(map()) :: Phoenix.LiveView.Rendered.t()
  def controls(assigns) do
    ~H"""
    <div
      :if={@links == :invalid}
      role="status"
      id="directory-expired"
      class="flex flex-wrap items-center gap-2 text-sm"
    >
      List unavailable.
      <button type="button" class="btn btn-sm" phx-click="directory-retry">Retry</button>
      <.link navigate={@base} class="btn btn-sm">Reopen list</.link>
    </div>
    <nav
      :if={is_map(@links)}
      id={@preview && "preview-navigation"}
      tabindex={@preview && "-1"}
      aria-label="Records in this list"
      aria-description={@preview && boundary(@links)}
      class="flex gap-1"
    >
      <.link
        :for={
          {direction, label, link} <- [
            {"previous", "Previous", @links.previous},
            {"next", "Next", @links.next}
          ]
        }
        :if={link}
        id={"directory-#{direction}"}
        aria-label={label <> " record"}
        patch={if @preview, do: link.preview}
        navigate={unless @preview, do: link.detail}
        class="btn btn-ghost btn-sm"
      >
        <.icon :if={direction == "previous"} name="hero-chevron-left" />{label}
        <.icon :if={direction == "next"} name="hero-chevron-right" />
      </.link>
    </nav>
    """
  end

  defp boundary(%{previous: nil, next: nil}), do: "Only record"
  defp boundary(%{previous: nil}), do: "First record"
  defp boundary(%{next: nil}), do: "Last record"
  defp boundary(_), do: nil
end
