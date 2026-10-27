defmodule CrmWeb.RecordComponents do
  @moduledoc """
  The pieces the CRM's pages are made of: a table's toolbar (search, the trash, the button that
  adds), a record page's title, an empty list.
  """

  use Phoenix.Component

  import CrmWeb.CoreComponents

  @doc """
  A table's toolbar: a search box, a link between the active records and the trash, and the
  page's actions. The search sends `"search"` with `%{"q" => text}`.
  """
  attr :id, :string, required: true
  attr :q, :string, default: ""
  attr :trash, :boolean, default: false
  attr :path, :string, required: true, doc: "the table's path, without parameters"
  attr :params, :map, default: %{}, doc: "the table's other parameters, kept across the toggle"
  slot :inner_block, doc: "filters beside the search"
  slot :actions

  def toolbar(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-end gap-3">
      <.form for={%{}} id={"#{@id}-search"} phx-change="search" phx-submit="search" class="w-64">
        <.input
          type="search"
          name="q"
          value={@q}
          placeholder="Search"
          phx-debounce="200"
          autocomplete="off"
        />
      </.form>
      {render_slot(@inner_block)}
      <div class="ml-auto flex items-center gap-2">
        <.link
          id={"#{@id}-trash"}
          patch={toggle_path(@path, @params, @trash)}
          class="btn btn-ghost btn-sm"
        >
          <.icon name={if(@trash, do: "hero-arrow-uturn-left", else: "hero-trash")} />
          {if(@trash, do: "Back to the list", else: "Trash")}
        </.link>
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  defp toggle_path(path, params, trash) do
    params = if trash, do: Map.delete(params, "trash"), else: Map.put(params, "trash", "true")
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: path, else: path <> "?" <> query
  end

  @doc "A record page's title, with a badge when the record is in the trash."
  attr :title, :string, required: true
  attr :eyebrow, :string, required: true
  attr :deleted, :boolean, default: false
  slot :actions

  def record_title(assigns) do
    ~H"""
    <div class="flex flex-wrap items-start justify-between gap-4">
      <div class="space-y-1">
        <p class="eh-eyebrow">{@eyebrow}</p>
        <h1 id="record-title" class="eh-section-title">{@title}</h1>
        <span :if={@deleted} id="record-in-trash" class="badge badge-error">In the trash</span>
      </div>
      <div class="flex flex-wrap gap-2">{render_slot(@actions)}</div>
    </div>
    """
  end

  @doc "The star that makes a record one of the person's favorites, or takes it off."
  attr :kind, :string, required: true
  attr :id, :string, required: true
  attr :favorites, :any, required: true, doc: "the person's favorites, as `{kind, id}`"

  def favorite_button(assigns) do
    assigns =
      assign(assigns, :starred, MapSet.member?(assigns.favorites, {assigns.kind, assigns.id}))

    ~H"""
    <button
      id="favorite"
      type="button"
      phx-click="favorite"
      phx-value-kind={@kind}
      phx-value-id={@id}
      class="btn btn-ghost"
      aria-pressed={to_string(@starred)}
      aria-label={if(@starred, do: "Remove from favorites", else: "Add to favorites")}
    >
      <.icon name={if(@starred, do: "hero-star-solid", else: "hero-star")} />
    </button>
    """
  end

  @doc "A short panel saying a list is empty."
  attr :id, :string, required: true
  slot :inner_block, required: true

  def empty(assigns) do
    ~H"""
    <p id={@id} class="eh-body text-fg-tertiary py-6">{render_slot(@inner_block)}</p>
    """
  end
end
