defmodule CrmWeb.Live.Files do
  @moduledoc """
  The files of a record, a note, a task or a meeting: listed, uploaded, deleted to the trash,
  restored and destroyed for good. A page calls `mount/3` with the field that names its target, renders
  `files/1`, and the events are handled here, through a hook on the page's `handle_event`.

  An upload is stored (`Crm.Attachments.FileStore`) and claimed by `crm.attach_file` in one
  transaction, so a refused attachment leaves no file behind.
  """

  use Phoenix.Component

  import CrmWeb.CoreComponents
  import CrmWeb.RecordComponents
  import Phoenix.LiveView

  alias Crm.Attachments.FileStore
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @doc """
  Sets the files up on a page: `field` names the target (`:company_id`, …, `:calendar_event_id`)
  and `id` the target itself.
  """
  @spec mount(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket, field, id) do
    socket
    |> assign(:files_target, {field, id})
    |> assign(:files_trash, false)
    |> allow_upload(:file, accept: :any, max_entries: 1, max_file_size: FileStore.max_size())
    |> attach_hook(:files, :handle_event, &handle_event/3)
    |> load()
  end

  @doc "Points the files at another target, as the meetings of a record do."
  @spec target(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def target(socket, field, id), do: socket |> assign(:files_target, {field, id}) |> load()

  @doc "Reads the files again."
  @spec load(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def load(%{assigns: %{files_target: {_field, id}, files_trash: trash}} = socket) do
    assign(
      socket,
      :files,
      ContractCall.rows(socket, "crm.attachments_of_record", %{record_id: id, in_trash: trash})
    )
  end

  @doc false
  def handle_event("validate_file", _params, socket), do: {:halt, socket}

  def handle_event("attach_file", _params, socket) do
    {field, id} = socket.assigns.files_target

    results =
      consume_uploaded_entries(socket, :file, fn %{path: path}, entry ->
        {:ok, attach(socket, field, id, File.read!(path), entry)}
      end)

    socket =
      case results do
        [{:error, message}] -> put_flash(socket, :error, message)
        [:ok] -> put_flash(socket, :info, "File attached")
        [] -> put_flash(socket, :error, "Choose a file first.")
      end

    {:halt, load(socket)}
  end

  def handle_event("files_trash", _params, socket),
    do: {:halt, socket |> assign(:files_trash, !socket.assigns.files_trash) |> load()}

  def handle_event("cancel_file", %{"ref" => ref}, socket),
    do: {:halt, cancel_upload(socket, :file, ref)}

  def handle_event("file_action", %{"action" => action, "id" => id}, socket)
      when action in ~w(delete restore destroy) do
    {:halt,
     socket
     |> result(ContractCall.command(socket, "crm.#{action}_attachment", %{attachment_id: id}))
     |> load()}
  end

  def handle_event(_event, _params, socket), do: {:cont, socket}

  defp attach(socket, field, id, bytes, entry) do
    Crm.Repo.transaction(fn ->
      {:ok, file_id} = FileStore.store(bytes, entry.client_type)

      input =
        Map.merge(%{field => id}, %{
          file_id: file_id,
          name: entry.client_name,
          content_type: Records.blank(entry.client_type),
          category: category(entry.client_type, entry.client_name)
        })

      case ContractCall.command(socket, "crm.attach_file", input) do
        {:ok, _receipt} -> :ok
        {:error, message} -> Crm.Repo.rollback(message)
      end
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, message} -> {:error, message}
    end
  end

  defp result(socket, {:ok, _receipt}), do: socket
  defp result(socket, {:error, message}), do: put_flash(socket, :error, message)

  @doc "A file's category, as Twenty tells it from its type and its name."
  @spec category(String.t() | nil, String.t()) :: atom()
  def category(type, name) do
    extension = name |> Path.extname() |> String.downcase()

    cond do
      String.starts_with?(type || "", "image/") -> :image
      String.starts_with?(type || "", "audio/") -> :audio
      String.starts_with?(type || "", "video/") -> :video
      extension in ~w(.zip .tar .gz .rar .7z) -> :archive
      extension in ~w(.ppt .pptx .key .odp) -> :presentation
      extension in ~w(.xls .xlsx .csv .numbers .ods) -> :spreadsheet
      extension in ~w(.pdf .doc .docx .txt .md .rtf .odt .pages .vtt .srt) -> :text_document
      true -> :other
    end
  end

  @doc "The files, the trash of them, and the upload."
  attr :files, :list, required: true
  attr :uploads, :map, required: true
  attr :trash, :boolean, required: true
  attr :actor, :any, required: true
  attr :title, :string, default: "Files"

  def files(assigns) do
    ~H"""
    <section id="files" class="space-y-3">
      <div class="flex items-center justify-between">
        <h2 class="eh-h3">{if(@trash, do: "#{@title} in the trash", else: @title)}</h2>
        <button id="files-trash" type="button" phx-click="files_trash" class="btn btn-ghost btn-sm">
          {if(@trash, do: "Back to the files", else: "Trash")}
        </button>
      </div>

      <.form
        :if={!@trash && ContractCall.can?(@actor, "crm.attach_file")}
        for={%{}}
        id="upload-form"
        phx-change="validate_file"
        phx-submit="attach_file"
        class="flex flex-wrap items-center gap-2"
      >
        <.live_file_input upload={@uploads.file} class="file-input file-input-sm" />
        <.button id="upload-submit" variant="primary">Attach</.button>
        <p
          :for={entry <- @uploads.file.entries}
          :if={entry.valid? == false}
          class="text-error eh-caption"
        >
          {entry.client_name}: {upload_error(@uploads.file, entry)}
        </p>
      </.form>

      <.empty :if={@files == []} id="files-empty">
        {if(@trash, do: "The trash is empty.", else: "No files yet.")}
      </.empty>
      <ul id="file-list" class="divide-y divide-line-faint">
        <li
          :for={file <- @files}
          id={"file-#{file.attachment_id}"}
          class="flex items-center gap-3 py-2"
        >
          <.icon name="hero-paper-clip" class="size-4 text-fg-tertiary" />
          <a href={"/attachments/#{file.attachment_id}"} class="eh-body flex-1" download>{file.name}</a>
          <span class="badge">{Labels.label(:file_category, file.category)}</span>
          <span class="eh-caption text-fg-tertiary">{size(file.size)}</span>
          <button
            :if={!@trash && ContractCall.can?(@actor, "crm.delete_attachment")}
            id={"delete-file-#{file.attachment_id}"}
            type="button"
            phx-click="file_action"
            phx-value-action="delete"
            phx-value-id={file.attachment_id}
            class="btn btn-ghost btn-xs"
          >
            Delete
          </button>
          <button
            :if={@trash && ContractCall.can?(@actor, "crm.restore_attachment")}
            id={"restore-file-#{file.attachment_id}"}
            type="button"
            phx-click="file_action"
            phx-value-action="restore"
            phx-value-id={file.attachment_id}
            class="btn btn-ghost btn-xs"
          >
            Restore
          </button>
          <button
            :if={@trash && ContractCall.can?(@actor, "crm.destroy_attachment")}
            id={"destroy-file-#{file.attachment_id}"}
            type="button"
            phx-click="file_action"
            phx-value-action="destroy"
            phx-value-id={file.attachment_id}
            data-confirm="Delete this file for good?"
            class="btn btn-ghost btn-xs text-error"
          >
            Delete for good
          </button>
        </li>
      </ul>
    </section>
    """
  end

  defp upload_error(upload, entry) do
    case upload_errors(upload, entry) do
      [:too_large | _] -> "A file is at most 25 MB"
      [:too_many_files | _] -> "One file at a time"
      _other -> "This file cannot be attached"
    end
  end

  defp size(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MB"
  defp size(bytes) when bytes >= 1024, do: "#{div(bytes, 1024)} KB"
  defp size(bytes), do: "#{bytes} B"
end
