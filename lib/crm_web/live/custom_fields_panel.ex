defmodule CrmWeb.CustomFieldsPanel do
  @moduledoc "Signed-in workspace field settings."
  use CrmWeb, :live_component
  alias CrmWeb.Live.FieldSettings
  @types ~w(text number money boolean date single_choice)
  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    if Map.has_key?(socket.assigns, :state), do: {:ok, socket}, else: {:ok, load(socket, %{})}
  end

  defp load(socket, opts), do: put(socket, FieldSettings.load(socket.assigns.session, opts))

  defp put(socket, state) do
    field = state && state.version
    constraints = if field, do: Jason.decode!(field.constraints, floats: :decimals), else: %{}

    assign(socket,
      state: state,
      draft: %{},
      type: if(field, do: to_string(field.field_type), else: "text"),
      constraints: constraints,
      types: @types,
      message: nil,
      confirm: false
    )
  end

  @impl true
  def handle_event(event, params, socket) do
    s = socket.assigns.state

    if s && CrmWeb.ContractCall.actor(socket.assigns.session) == {:ok, s.actor} do
      {:noreply, event(event, params, s, socket)}
    else
      {:noreply, load(socket, %{})}
    end
  end

  defp event("filter", p, _s, socket),
    do:
      load(socket, %{
        kind: Crm.CustomFields.Rules.kind(p["kind"]),
        status: if(p["status"] == "archived", do: :archived, else: :active),
        cursor: p["cursor"] || "start"
      })

  defp event("select", %{"id" => id}, s, socket),
    do: load(socket, %{kind: s.kind, status: s.status, id: id, cursor: s.cursor})

  defp event("version", %{"step" => step}, %{version: %{}} = s, socket) when step in ["1", "-1"],
    do:
      load(socket, %{
        kind: s.kind,
        status: s.status,
        id: s.current.field_id,
        version: s.version.version + String.to_integer(step),
        cursor: s.cursor
      })

  defp event("edit", %{"field" => attrs}, s, socket) when is_map(attrs) do
    type =
      if is_nil(s.current) and attrs["type"] in @types,
        do: attrs["type"],
        else: socket.assigns.type

    draft = for {k, v} <- attrs, is_binary(v), into: %{}, do: {k, v}
    assign(socket, type: type, draft: draft)
  end

  defp event("confirm", _, _, socket), do: assign(socket, confirm: true)
  defp event("cancel", _, _, socket), do: assign(socket, confirm: false)

  defp event("archive", _, s, %{assigns: %{confirm: true}} = socket),
    do: submit(socket, s, "archive", %{})

  defp event("save", %{"field" => attrs, "submission" => key}, %{key: key} = s, socket),
    do: submit(socket, s, if(s.current, do: "revise", else: "define"), attrs)

  defp event(_, _, _, socket), do: socket

  defp submit(socket, s, op, attrs) do
    case FieldSettings.submit(socket.assigns.session, s, op, attrs) do
      {:ok, result} ->
        put(socket, result) |> assign(message: "Version #{result.current.version} saved.")

      {:error, msg} ->
        assign(socket, message: msg, confirm: false)
    end
  end

  defp choices(data),
    do: Enum.map_join(data["options"] || [], "\n", &(&1["id"] <> " = " <> &1["label"]))

  defp title(type), do: type |> to_string() |> String.replace("_", " ") |> String.capitalize()
  @impl true
  def render(assigns) do
    s = assigns.state
    f = s && s.version
    edit = s && if(f, do: s.revise and f == s.current and f.status == :active, else: s.define)
    assigns = assign(assigns, s: s, f: f, edit: edit)

    ~H"""
    <section id="custom-fields">
      <header class="flex flex-wrap items-center justify-between gap-3">
        <h1 class="text-[22px] font-medium">Custom fields</h1>
        <button
          :if={@s && @s.read && @s.define}
          class="btn btn-accent"
          phx-click="filter"
          phx-value-kind={@s.kind}
          phx-target={@myself}
        ><.icon name="hero-plus" class="size-4" /> New field</button>
      </header>
      <p class="mt-1 text-fg-secondary">
        Manage field definitions. Record values are unavailable here.
      </p>
      <p :if={!@s || !@s.read} class="mt-6" role="status">
        Field administration and separate field and record read grants are required.
      </p>
      <div :if={@s && @s.read} class="mt-5">
        <form id="field-filter" phx-change="filter" phx-target={@myself} class="flex flex-wrap gap-3">
          <label>Record
          <select class="select" name="kind"><option
            :for={k <- @s.kinds}
            value={k}
            selected={k == @s.kind}
          >
            {title(k)}
          </option></select></label>
          <label>Show
          <select class="select" name="status"><option
            :for={k <- [:active, :archived]}
            value={k}
            selected={k == @s.status}
          >
            {title(k)}
          </option></select></label>
        </form>
        <div class="mt-5 grid min-w-0 items-start gap-4 xl:grid-cols-[minmax(0,1fr)_minmax(0,1.35fr)]">
          <div class="flex min-w-0 flex-col divide-y divide-line-faint overflow-hidden rounded-lg border border-line-soft bg-surface-3">
            <p :if={@s.rows == []} class="p-4 text-fg-secondary">No {@s.status} fields.</p>
            <button
              :for={row <- @s.rows}
              class="p-3 text-left font-medium break-words hover:bg-surface-2 aria-pressed:bg-surface-1"
              phx-click="select"
              phx-target={@myself}
              phx-value-id={row.field_id}
              aria-pressed={to_string((@s.current && @s.current.field_id == row.field_id) || false)}
            >
              {row.name}<span class="block text-xs text-fg-secondary">{title(row.field_type)} · v{row.version}</span>
            </button>
            <button
              :if={@s.cursor != "start"}
              class="btn btn-sm"
              phx-target={@myself}
              phx-click="filter"
              phx-value-kind={@s.kind}
              phx-value-status={@s.status}
            >First page</button>
            <button
              :if={@s.more}
              class="btn btn-sm"
              phx-target={@myself}
              phx-click="filter"
              phx-value-kind={@s.kind}
              phx-value-status={@s.status}
              phx-value-cursor={List.last(@s.rows).field_id}
            >Next page</button>
          </div>
          <div class="min-w-0 space-y-4 rounded-lg border border-line-soft bg-surface-3 p-4">
            <p :if={@message} role="status" class="rounded-lg bg-surface-3 p-3">{@message}</p>
            <div :if={@f} class="flex flex-wrap items-center gap-2">
              <strong>Version {@f.version} of {@s.current.version} · {title(@f.status)}</strong>
              <button
                :if={@f.version > 1}
                class="btn btn-sm"
                phx-click="version"
                phx-value-step="-1"
                phx-target={@myself}
              >Older</button>
              <button
                :if={@f.version < @s.current.version}
                class="btn btn-sm"
                phx-click="version"
                phx-value-step="1"
                phx-target={@myself}
              >Newer</button>
            </div>
            <p :if={@edit} class="rounded-lg border border-line-soft bg-surface-1 p-3 text-sm">
              Every version is permanently retained as immutable business configuration, even after archive. Exclude personal data, record values and secrets.
            </p>
            <form
              :if={@edit || @f}
              id={"field-editor-"<>@s.key}
              phx-change="edit"
              phx-submit="save"
              phx-target={@myself}
            >
              <input type="hidden" name="submission" value={@s.key} />
              <fieldset disabled={!@edit} class="grid min-w-0 gap-4">
                <label>Name<input
                  class="input w-full"
                  name="field[name]"
                  required
                  maxlength="160"
                  value={@draft["name"] || (@f && @f.name)}
                /></label>
                <label>Stable key<input
                  class="input w-full"
                  name="field[key]"
                  readonly={!!@f}
                  pattern="[a-z][a-z0-9_]{0,62}"
                  required
                  placeholder="market_segment"
                  value={@draft["key"] || (@f && @f.key)}
                /></label>
                <label>Type<select class="select w-full" disabled={!!@f} name="field[type]"><option
                  :for={t <- @types}
                  selected={t == @type}
                  value={t}
                >
                  {title(t)}
                </option></select></label>
                <label :if={@type == "text"}>Maximum length<input
                  class="input w-full"
                  type="number"
                  min="1"
                  max="100000"
                  name="field[max_length]"
                  value={@draft["max_length"] || @constraints["max_length"]}
                /></label>
                <label :if={@type == "money"}>Currency<input
                  class="input w-full"
                  pattern="[A-Z]{3}"
                  required
                  name="field[currency]"
                  placeholder="USD"
                  value={@draft["currency"] || @constraints["currency"]}
                /></label>
                <label :for={k <- ~w(min max)} :if={@type in ~w(money number date)}>{title(k)}<input
                  class="input w-full"
                  type={if @type == "date", do: "date", else: "number"}
                  step="any"
                  name={"field[#{k}]"}
                  value={@draft[k] || to_string(@constraints[k])}
                /></label>
                <label :if={@type == "single_choice"}>Options · one stable ID = label per line, at least two<textarea
                  class="textarea w-full"
                  name="field[choices]"
                  required
                  placeholder="small = Small\nlarge = Large"
                >{@draft["choices"] || choices(@constraints)}</textarea></label>
                <label>Help text<textarea class="textarea w-full" name="field[description]">{@draft["description"] || (@f && @f.description)}</textarea></label>
                <p>Read and edit access require explicit grants.</p>
                <button :if={@edit} class="btn btn-accent">{if @f,
                  do: "Save new version",
                  else: "Define field"}</button>
              </fieldset>
            </form>
            <p :if={@s.dependency}>Current dependencies · {@s.dependency.status}</p>
            <div :if={@s.archive && @f && @f == @s.current && @f.status == :active}>
              <button :if={!@confirm} class="btn" phx-target={@myself} phx-click="confirm">Archive field</button>
              <div :if={@confirm}>
                <p>Archive this field permanently? All versions remain readable.</p>
                <button class="btn btn-error" phx-target={@myself} phx-click="archive">Confirm archive</button>
                <button class="btn" phx-target={@myself} phx-click="cancel">Cancel</button>
              </div>
            </div>
          </div>
        </div>
      </div>
    </section>
    """
  end
end
