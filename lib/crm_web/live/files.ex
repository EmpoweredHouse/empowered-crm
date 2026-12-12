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
  alias CrmWeb.Live.{Labels, RecordPanel, Records}

  @doc """
  Sets the files up on a page: `field` names the target (`:company_id`, …, `:calendar_event_id`)
  and `id` the target itself.
  """
  @spec mount(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket, field, id) do
    socket
    |> setup(field, id)
    |> attach_hook(:files, :handle_event, &handle_event/3)
    |> load()
  end

  @doc "Prepares uploads without reading files until the tab opens."
  @spec setup(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def setup(socket, field, id) do
    socket
    |> assign(:files_target, {field, id})
    |> assign(:files_trash, false)
    |> allow_upload(:file, accept: :any, max_entries: 1, max_file_size: FileStore.max_size())
  end

  @doc "Points the files at another target, as the meetings of a record do."
  @spec target(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def target(socket, field, id) do
    socket
    |> clear_uploads()
    |> assign(files_target: {field, id}, files_trash: false)
  end

  defp clear_uploads(socket) do
    Enum.reduce(socket.assigns.uploads.file.entries, socket, &cancel_upload(&2, :file, &1.ref))
  end

  @doc "Reads the files again."
  @spec load(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def load(socket), do: load(socket, ContractCall.actor(socket))

  defp load(%{assigns: %{files_target: {_field, id}, files_trash: trash}} = socket, session) do
    params = %{
      record_id: id,
      in_trash: trash,
      target: socket.assigns.files_target,
      parent: get_in(socket.assigns, [:tab_record, :id])
    }

    RecordPanel.load(
      assign(socket, :files_title, "Files"),
      "crm.attachments_of_record",
      params,
      session
    )
  end

  @doc false
  def handle_event("retry_panel", _, %{assigns: %{panel_result: :unavailable}} = socket),
    do: {:halt, load(socket)}

  def handle_event("retry_panel", _, socket), do: {:halt, socket}

  def handle_event(event, _, %{assigns: %{tab: tab}} = socket)
      when tab != "files" and
             event in ~w(files_trash file_action attach_file validate_file cancel_file),
      do: {:halt, socket}

  def handle_event(event, _, %{assigns: %{panel_result: state}} = socket)
      when is_atom(state) and event in ~w(files_trash file_action attach_file),
      do: {:halt, socket}

  def handle_event("validate_file", _params, socket), do: {:halt, load(socket)}

  def handle_event("files_trash", _params, socket),
    do: {:halt, socket |> assign(:files_trash, !socket.assigns.files_trash) |> load()}

  def handle_event("cancel_file", %{"ref" => ref}, socket),
    do: {:halt, socket |> cancel_upload(:file, ref) |> load()}

  def handle_event("file_action", %{"action" => action, "id" => id}, socket)
      when action in ~w(delete restore destroy) do
    {:halt, change(socket, {:action, action, id})}
  end

  def handle_event("attach_file", _, socket) do
    results =
      consume_uploaded_entries(socket, :file, fn %{path: path}, entry ->
        {:ok, {File.read!(path), entry}}
      end)

    case results do
      [{bytes, entry}] -> {:halt, change(socket, {:upload, bytes, entry})}
      [] -> {:halt, socket |> load() |> put_flash(:error, "Choose a file first.")}
    end
  end

  def handle_event(_event, _params, socket), do: {:cont, socket}

  # Serialize the fresh panel check and command with sharing changes. Read the
  # upload before taking the append lock and render only after commit.
  defp change(socket, operation) do
    session = ContractCall.actor(socket)

    outcome =
      Crm.Repo.transact(fn ->
        :ok = EhosContract.Store.lock(Crm.Repo)
        checked = load(socket, session)

        case checked.assigns.panel_result do
          {:ok, _} -> apply_change(checked.assigns, operation)
          _ -> {:ok, {:blocked, checked}}
        end
      end)

    case outcome do
      {:ok, {:blocked, checked}} -> checked
      _ -> socket |> result(outcome) |> load()
    end
  end

  defp apply_change(
         %{panel_result: {:ok, files}, files_trash: trash, panel_actor: actor},
         {:action, action, id}
       )
       when (trash and action in ~w(restore destroy)) or (not trash and action == "delete") do
    if Enum.any?(files, &(&1.attachment_id == id)) do
      ContractCall.command(actor, "crm.#{action}_attachment", %{attachment_id: id})
    else
      {:ok, :ignored}
    end
  end

  defp apply_change(
         %{
           panel_result: {:ok, _},
           files_trash: false,
           panel_actor: actor,
           files_target: {field, id}
         },
         {:upload, bytes, entry}
       ) do
    {:ok, file_id} = FileStore.store(bytes, entry.client_type)

    input = %{
      field => id,
      file_id: file_id,
      name: entry.client_name,
      content_type: Records.blank(entry.client_type),
      category: category(entry.client_type, entry.client_name)
    }

    with {:ok, _receipt} <- ContractCall.command(actor, "crm.attach_file", input),
         do: {:ok, :attached}
  end

  defp apply_change(_, _), do: {:ok, :ignored}

  defp result(socket, {:ok, :attached}), do: put_flash(socket, :info, "File attached")
  defp result(socket, {:ok, _}), do: socket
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
  attr :result, :any, required: true
  attr :uploads, :map, required: true
  attr :trash, :boolean, required: true
  attr :actor, :any, required: true
  attr :title, :string, default: "Files"

  def files(assigns) do
    ~H"""
    <RecordPanel.content :let={files} result={@result}>
      <.listing files={files} actor={@actor} title={@title} trash={@trash} uploads={@uploads} />
    </RecordPanel.content>
    """
  end

  defp listing(assigns) do
    ~H"""
    <section id="files" class="flex flex-col gap-3">
      <div class="flex items-center justify-between">
        <h2 class="text-[14px] font-medium">
          {if(@trash, do: "#{@title} in the trash", else: @title)}
        </h2>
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
        class="flex flex-wrap items-center gap-2 rounded-[8px] border border-dashed border-line-strong px-4 py-4"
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
      <ul
        id="file-list"
        class={[
          "rounded-[8px] border border-line-faint bg-surface-3",
          @files == [] && "hidden"
        ]}
      >
        <li
          :for={file <- @files}
          id={"file-#{file.attachment_id}"}
          class="flex flex-wrap items-center gap-3 border-b border-line-faint px-4 py-2.5 last:border-b-0"
        >
          <span class="grid h-9 w-8 shrink-0 place-items-center rounded border border-line-strong text-[10px] font-medium uppercase">
            {extension(file.name)}
          </span>
          <span
            :if={!ContractCall.can?(@actor, "crm.find_attachment")}
            class="min-w-0 flex-1 truncate font-medium"
          >{file.name}</span>
          <a
            :if={ContractCall.can?(@actor, "crm.find_attachment")}
            href={"/attachments/#{file.attachment_id}"}
            class="min-w-0 flex-1 truncate font-medium hover:underline"
            download
          >
            {file.name}
          </a>
          <.chip>{Labels.label(:file_category, file.category)}</.chip>
          <span class="text-[12px] tabular-nums text-fg-tertiary">{size(file.size)}</span>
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

  defp extension(name) do
    case name |> to_string() |> Path.extname() |> String.trim_leading(".") do
      "" -> "file"
      ext -> String.slice(ext, 0, 4)
    end
  end
end
