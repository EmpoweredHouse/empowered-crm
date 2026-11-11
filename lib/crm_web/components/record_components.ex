defmodule CrmWeb.RecordComponents do
  @moduledoc """
  The pieces the CRM's pages are made of: a table's toolbar (search, filters, the trash), a
  switch between views, a record's name with its initial, a chip, a workspace member, a panel
  for a form, a record page's title, an empty list.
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

  @doc """
  A record's name with its initial in a tile: square for a company or a thing, round for a
  person. With `path`, the name links to the record's page.
  """
  attr :name, :string, required: true
  attr :shape, :atom, default: :square, values: [:square, :round]
  attr :path, :string, default: nil

  def record_name(assigns) do
    ~H"""
    <span class="inline-flex min-w-0 items-center gap-2 font-medium">
      <.initial label={@name} shape={@shape} />
      <.link :if={@path} navigate={@path} class="truncate hover:underline">{@name}</.link>
      <span :if={!@path} class="truncate">{@name}</span>
    </span>
    """
  end

  @doc "A label's first letter in a tile: dark and square for a record, round for a person."
  attr :label, :string, required: true
  attr :shape, :atom, default: :square, values: [:square, :round, :outline]

  def initial(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "inline-grid shrink-0 place-items-center font-medium",
        @shape == :square && "size-5 rounded bg-fg text-[10px] text-canvas",
        @shape == :round &&
          "size-6 rounded-full border border-line-soft bg-surface-1 text-[10px] text-fg-secondary",
        @shape == :outline &&
          "size-[18px] rounded border border-line-soft text-[9px] text-fg-secondary"
      ]}
    >
      {first_letter(@label)}
    </span>
    """
  end

  @doc "A value from a short list, such as a stage or a status, as a chip."
  slot :inner_block, required: true
  attr :rest, :global

  def chip(assigns) do
    ~H"""
    <span
      class="inline-flex h-6 items-center gap-1.5 whitespace-nowrap rounded border border-line-soft bg-surface-2 px-2 text-[12px] text-fg-secondary"
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc "A workspace member, as EHOS names them, with their initial; nothing for nobody."
  attr :id, :string, default: nil

  def member(assigns) do
    ~H"""
    <span :if={@id} class="inline-flex items-center gap-1.5">
      <.initial label={@id |> String.replace_prefix("member-", "")} shape={:outline} />
      <span class="eh-record text-fg-secondary">{@id}</span>
    </span>
    """
  end

  @doc "The panel a page's form to add a record is drawn in."
  attr :title, :string, required: true
  slot :inner_block, required: true

  def form_panel(assigns) do
    ~H"""
    <section class="rounded-xl border border-line-faint bg-surface-3 p-4">
      <h2 class="mb-3 text-[14px] font-medium">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc false
  def first_letter(label) do
    case label |> to_string() |> String.trim() |> String.first() do
      nil -> "·"
      letter -> String.upcase(letter)
    end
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
