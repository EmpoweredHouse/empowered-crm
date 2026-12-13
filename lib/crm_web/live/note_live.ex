defmodule CrmWeb.NoteLive do
  @moduledoc """
  A note's page: its title and text, changed in place; the records it is linked to, linked and
  unlinked here; and its timeline. From here it is deleted to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{LinkTargets, Records, RecordTabs}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    socket = socket |> assign(:note_id, id) |> load()

    case socket.assigns.note do
      nil ->
        {:ok, socket |> put_flash(:error, "No such note") |> push_navigate(to: ~p"/notes")}

      note ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(note.title, "Note"))
         |> assign(:editing, params["edit"] == "true")
         |> assign(:form, edit_form(note))
         |> LinkTargets.assign_targets()
         |> CrmWeb.Live.Files.mount(:note_id, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.note_id

    socket
    |> assign(:note, ContractCall.row(socket, "crm.find_note", %{note_id: id}))
    |> assign(:timeline, ContractCall.rows(socket, "crm.timeline", %{record_id: id}))
  end

  @impl true
  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket.assigns.note))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("save", %{"note" => params}, socket) do
    body = Records.to_map(socket.assigns.note.body) || %{}

    input = %{
      note_id: socket.assigns.note_id,
      title: Records.blank(params["title"]),
      # The text is written as markdown; the editor's document, which the page cannot edit,
      # no longer says the same, so it is dropped.
      body: body |> Map.put(:markdown, Records.blank(params["body"])) |> Map.delete(:tiptap)
    }

    case ContractCall.command(socket, "crm.edit_note", input) do
      {:ok, _receipt} ->
        {:noreply,
         socket |> put_flash(:info, "Note changed") |> assign(:editing, false) |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :note))}
    end
  end

  def handle_event("link", %{"record" => record}, socket),
    do: link(socket, "crm.link_note", record, "Linked")

  def handle_event("unlink", %{"record" => record}, socket),
    do: link(socket, "crm.unlink_note", record, "Unlinked")

  def handle_event("delete", _params, socket),
    do:
      command(
        socket,
        "crm.delete_note",
        %{note_id: socket.assigns.note_id},
        "Note deleted to the trash"
      )

  def handle_event("restore", _params, socket),
    do: command(socket, "crm.restore_note", %{note_id: socket.assigns.note_id}, "Note restored")

  def handle_event("destroy", _params, socket) do
    case ContractCall.command(socket, "crm.destroy_note", %{note_id: socket.assigns.note_id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Note deleted for good")
         |> push_navigate(to: ~p"/notes?trash=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp link(socket, name, record, done) do
    case LinkTargets.fields(record) do
      nil -> {:noreply, put_flash(socket, :error, "Choose a record first.")}
      fields -> command(socket, name, Map.put(fields, "note_id", socket.assigns.note_id), done)
    end
  end

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _receipt} -> {:noreply, socket |> put_flash(:info, done) |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp edit_form(note),
    do: to_form(%{"title" => note.title, "body" => Records.get(note.body, :markdown)}, as: :note)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.note.deleted_at != nil)

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title back={~p"/notes"} parent="Notes">{Records.name(@note.title, "Untitled note")}</:title>
      <:actions>
        <.favorite_button kind="note" id={@note_id} favorites={@favorite_keys} />
        <.button
          :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_note")}
          id="edit-note"
          phx-click="edit"
        >
          <.icon name="hero-pencil-square" /> Edit
        </.button>
        <.button
          :if={!@deleted && ContractCall.can?(@actor, "crm.delete_note")}
          id="delete-note"
          phx-click="delete"
          data-confirm="Delete this note to the trash?"
          class="btn btn-ghost"
        >
          <.icon name="hero-trash" /> Delete
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.restore_note")}
          id="restore-note"
          phx-click="restore"
          variant="primary"
        >
          Restore
        </.button>
        <.button
          :if={@deleted && ContractCall.can?(@actor, "crm.destroy_note")}
          id="destroy-note"
          phx-click="destroy"
          data-confirm="Delete this for good? It cannot be restored."
          class="btn btn-error btn-soft"
        >
          Delete for good
        </.button>
      </:actions>

      <.record_page
        name={Records.name(@note.title, "Untitled note")}
        meta={Records.added_and_changed(@note)}
        deleted={@deleted}
      >
        <:aside>
          <LinkTargets.linked
            links={LinkTargets.of(@note)}
            names={@target_names}
            options={@target_options}
            can_link={!@deleted && ContractCall.can?(@actor, "crm.link_note")}
            can_unlink={!@deleted && ContractCall.can?(@actor, "crm.unlink_note")}
          />
        </:aside>

        <div class="flex flex-col gap-6 p-4 md:p-6">
          <.panel :if={@editing} class="p-4">
            <.form for={@form} id="note-form" phx-submit="save">
              <.input field={@form[:title]} label="Title" />
              <.input field={@form[:body]} type="textarea" label="Note" rows="10" />
              <div class="flex gap-2 pt-2">
                <.button id="note-form-submit" variant="primary">Save</.button>
                <.button type="button" phx-click="cancel">Cancel</.button>
              </div>
            </.form>
          </.panel>

          <.panel :if={!@editing} class="p-5">
            <article
              id="note-body"
              class="max-w-[70ch] whitespace-pre-wrap leading-relaxed"
              phx-no-format
            >{Records.get(@note.body, :markdown) || "Nothing written yet."}</article>
          </.panel>

          <CrmWeb.Live.Files.files
            result={@panel_result}
            uploads={@uploads}
            trash={@files_trash}
            actor={@panel_actor}
          />

          <section class="flex flex-col gap-3">
            <h2 class="text-[14px] font-medium">Timeline</h2>
            <RecordTabs.activities rows={@timeline} links={false} />
          </section>
        </div>
      </.record_page>
    </Layouts.crm>
    """
  end
end
