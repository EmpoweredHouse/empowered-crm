defmodule CrmWeb.NotesLive do
  @moduledoc """
  Every note, as a table: searched by title and text, sorted by a column, and the trash, from
  where a note is restored. A note is written here, and opened on its own page, where it is
  linked to the records it is about.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @sorts ~w(title added changed)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Notes")
     |> stream_configure(:notes, dom_id: &"note-#{&1.note_id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:trash, params["trash"] == "true")
     |> assign(:q, params["q"] || "")
     |> assign(:sort, if(params["sort"] in @sorts, do: params["sort"], else: "added"))
     |> assign(:dir, if(params["dir"] == "asc", do: "asc", else: "desc"))
     |> assign(:params, Map.take(params, ~w(q sort dir trash)))
     |> load()}
  end

  defp load(socket) do
    %{trash: trash, q: q, sort: sort, dir: dir} = socket.assigns

    rows =
      socket
      |> ContractCall.rows("crm.list_notes", %{in_trash: trash})
      |> Records.search(q, &[&1.title, Records.get(&1.body, :markdown)])
      |> Records.sort(key(sort), dir)

    socket |> assign(:count, length(rows)) |> stream(:notes, rows, reset: true)
  end

  defp key("title"), do: & &1.title
  defp key("added"), do: & &1.added_at
  defp key("changed"), do: & &1.changed_at

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "q", q)))}

  def handle_event("add", _params, socket) do
    case ContractCall.command(socket, "crm.create_note", %{}) do
      {:ok, receipt} ->
        {:noreply, push_navigate(socket, to: ~p"/notes/#{receipt.identity.note_id}?edit=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.restore_note", %{note_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Note restored") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_note", %{note_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Note deleted for good") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp path(params) do
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: ~p"/notes", else: "/notes?" <> query
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-document-text" count={@count}>
        {if(@trash, do: "Notes in the trash", else: "Notes")}
      </:title>
      <:actions>
        <.button
          :if={!@trash && @navigation.can_create?}
          id="add-note"
          phx-click="add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Write a note
        </.button>
      </:actions>
      <:toolbar>
        <.toolbar id="notes-toolbar" q={@q} trash={@trash} path={~p"/notes"} params={@params} />
      </:toolbar>

      <.empty :if={@count == 0} id="notes-empty">
        {if(@trash, do: "The trash is empty.", else: "No notes match.")}
      </.empty>

      <.table
        :if={@count > 0}
        id="notes"
        rows={@streams.notes}
        sorting={%{sort: @sort, dir: @dir, path: ~p"/notes", params: @params}}
        row_click={fn {_id, n} -> JS.navigate(~p"/notes/#{n.note_id}") end}
      >
        <:col :let={{_id, note}} label="Title" sort="title">
          <span class="inline-flex items-center gap-2 font-medium">
            <.icon name="hero-document-text" class="size-4 shrink-0 text-fg-tertiary" />
            {Records.name(note.title, "Untitled note")}
          </span>
        </:col>
        <:col :let={{_id, note}} label="Linked to" num>
          {length(note.company_ids ++ note.person_ids ++ note.opportunity_ids)}
        </:col>
        <:col :let={{_id, note}} label="Written" sort="added" num>
          {Records.day(note.added_at)}
        </:col>
        <:col :let={{_id, note}} label="Changed" sort="changed" num>
          {Records.day(note.changed_at)}
        </:col>
        <:action :let={{_id, note}}>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.restore_note")}
            id={"restore-#{note.note_id}"}
            phx-click="restore"
            phx-value-id={note.note_id}
            class="btn btn-sm"
          >
            Restore
          </.button>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.destroy_note")}
            id={"destroy-#{note.note_id}"}
            phx-click="destroy"
            phx-value-id={note.note_id}
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-sm btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:action>
      </.table>
    </Layouts.crm>
    """
  end
end
