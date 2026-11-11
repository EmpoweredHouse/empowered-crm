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

  @doc """
  A record's page, inside a `flush` `Layouts.crm`: a column of its fields beside its tabs. The
  column starts with the record's initial, its name (`#record-title`), whether it is in the
  trash, and `meta`; `aside` follows (`fields/1`, `related/1`, a form while editing), and the
  content beside it is the inner block. On a phone the column comes first, the content under it.
  """
  attr :name, :string, required: true
  attr :shape, :atom, default: :square, values: [:square, :round]
  attr :meta, :string, default: nil, doc: "a line under the name: when it was added, changed"
  attr :deleted, :boolean, default: false
  slot :aside, required: true
  slot :inner_block, required: true

  def record_page(assigns) do
    ~H"""
    <div class="flex flex-1 flex-wrap items-stretch">
      <aside
        aria-label="Fields"
        class="flex min-w-0 flex-[1_1_380px] flex-col gap-5 border-b border-line-faint px-4 py-6 md:max-w-[400px] md:border-r md:border-b-0"
      >
        <div class="flex flex-col items-start gap-2.5 px-2">
          <span
            aria-hidden="true"
            class={[
              "grid size-12 place-items-center text-[20px] font-medium",
              @shape == :square && "rounded-[10px] bg-fg text-canvas",
              @shape == :round &&
                "rounded-full border border-line-soft bg-surface-1 text-fg-secondary"
            ]}
          >
            {first_letter(@name)}
          </span>
          <h1 id="record-title" class="text-[24px] font-medium leading-tight tracking-[-.01em]">
            {@name}
          </h1>
          <span :if={@deleted} id="record-in-trash" class="badge badge-error">In the trash</span>
          <span :if={@meta} class="text-[12px] text-fg-tertiary">{@meta}</span>
        </div>
        {render_slot(@aside)}
      </aside>
      <section class="flex min-w-0 flex-[999_1_520px] flex-col">{render_slot(@inner_block)}</section>
    </div>
    """
  end

  @doc "A record's fields, as label and value rows under a FIELDS heading."
  slot :field, required: true do
    attr :label, :string, required: true
    attr :icon, :string, doc: "a `hero-*` icon before the label"
  end

  def fields(assigns) do
    ~H"""
    <div class="flex flex-col">
      <.mono_label class="px-2 pb-1.5">Fields</.mono_label>
      <dl class="flex flex-col">
        <div
          :for={field <- @field}
          class="grid min-h-9 grid-cols-[9.5rem_minmax(0,1fr)] items-start gap-3 rounded-md px-2 py-2 hover:bg-surface-2"
        >
          <dt class="flex items-center gap-2 text-fg-tertiary">
            <.icon :if={field[:icon]} name={field.icon} class="size-4 shrink-0" />
            <span :if={!field[:icon]} class="w-4 shrink-0" />
            {field.label}
          </dt>
          <dd class="min-w-0 break-words">{render_slot(field)}</dd>
        </div>
      </dl>
    </div>
    """
  end

  @doc "Records related to the page's, under a heading with their count."
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :count, :integer, required: true
  slot :inner_block, required: true

  def related(assigns) do
    ~H"""
    <section id={@id} class="flex flex-col gap-1">
      <.mono_label class="px-2 pb-1">{@label} · {@count}</.mono_label>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "A short heading in mono capitals, as the design system's eyebrows are."
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def mono_label(assigns) do
    ~H"""
    <p class={[
      "font-mono text-[11px] font-medium uppercase tracking-[.05em] text-fg-tertiary",
      @class
    ]}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc "A panel on the canvas: a card for a widget, a list or a group of rows."
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <div id={@id} class={["rounded-xl border border-line-faint bg-surface-3", @class]} {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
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
      class="btn btn-ghost btn-sm btn-square h-9 w-9"
      aria-pressed={to_string(@starred)}
      aria-label={if(@starred, do: "Remove from favorites", else: "Add to favorites")}
    >
      <.icon
        name={if(@starred, do: "hero-star-solid", else: "hero-star")}
        class={["size-4", @starred && "text-accent-ink"]}
      />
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
