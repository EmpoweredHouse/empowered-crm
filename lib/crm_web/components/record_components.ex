defmodule CrmWeb.RecordComponents do
  @moduledoc """
  The pieces the CRM's pages are made of: a table's toolbar (search, filters, the trash), a
  switch between views, a record page's title, an empty list.
  """

  use Phoenix.Component

  import CrmWeb.CoreComponents

  @doc """
  A table's toolbar, for the band under a page's title (`Layouts.crm`'s `toolbar`): a search
  box, the page's filters, and a link between the active records and the trash. The search sends
  `"search"` with `%{"q" => text}`.
  """
  attr :id, :string, required: true
  attr :q, :string, default: ""
  attr :trash, :boolean, default: false
  attr :path, :string, required: true, doc: "the table's path, without parameters"
  attr :params, :map, default: %{}, doc: "the table's other parameters, kept across the toggle"
  slot :inner_block, doc: "filters beside the search"
  slot :trailing, doc: "controls before the trash link, such as a switch between views"

  def toolbar(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-center gap-2">
      <.form for={%{}} id={"#{@id}-search"} phx-change="search" phx-submit="search">
        <label class="flex h-9 w-56 items-center gap-2 rounded-lg border border-line-soft bg-surface-3 px-2.5 text-fg-tertiary focus-within:border-accent-border">
          <.icon name="hero-magnifying-glass" class="size-4 shrink-0" />
          <input
            type="search"
            name="q"
            value={@q}
            placeholder="Search"
            aria-label="Search"
            phx-debounce="200"
            autocomplete="off"
            class="min-w-0 flex-1 border-0 bg-transparent p-0 text-[13px] text-fg outline-none placeholder:text-fg-tertiary"
          />
        </label>
      </.form>
      {render_slot(@inner_block)}
      <div class="ml-auto flex flex-wrap items-center gap-2">
        {render_slot(@trailing)}
        <.link
          id={"#{@id}-trash"}
          patch={toggle_path(@path, @params, @trash)}
          class="btn btn-ghost btn-sm h-9 font-medium text-fg-secondary"
        >
          <.icon name={if(@trash, do: "hero-arrow-uturn-left", else: "hero-trash")} />
          {if(@trash, do: "Back to the list", else: "Trash")}
        </.link>
      </div>
    </div>
    """
  end

  @doc """
  A switch between two ways of seeing the same records, as one control: each option a link,
  the one shown marked.
  """
  attr :label, :string, required: true, doc: "what the switch chooses, for screen readers"

  slot :option, required: true do
    attr :id, :string
    attr :path, :string, required: true
    attr :on, :boolean
  end

  def view_switch(assigns) do
    ~H"""
    <div
      role="group"
      aria-label={@label}
      class="flex h-9 overflow-hidden rounded-md border border-line-soft"
    >
      <.link
        :for={option <- @option}
        id={option[:id]}
        navigate={option.path}
        aria-current={if(option[:on], do: "page")}
        class={[
          "flex items-center px-3 text-[13px] font-medium transition-colors",
          if(option[:on],
            do: "bg-fg text-canvas",
            else: "bg-surface-3 text-fg hover:bg-surface-2"
          )
        ]}
      >
        {render_slot(option)}
      </.link>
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
    <p
      id={@id}
      class="rounded-xl border border-dashed border-line-soft px-4 py-8 text-center eh-body text-fg-tertiary"
    >
      {render_slot(@inner_block)}
    </p>
    """
  end
end
