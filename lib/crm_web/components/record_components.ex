defmodule CrmWeb.RecordComponents do
  @moduledoc """
  The pieces the CRM's pages are made of: a table's toolbar (search, filters, the trash), a
  switch between views, a record's name with its initial, a chip, a status's mark, a workspace
  member, a panel for a form, a record opened beside a list, a record's page and its pieces, an
  empty list.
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
      <.form
        for={%{}}
        id={"#{@id}-search"}
        phx-change="search"
        phx-submit="search"
        class="relative [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
      >
        <.icon
          name="hero-magnifying-glass"
          class="pointer-events-none absolute top-1/2 left-2.5 z-10 size-4 -translate-y-1/2 text-fg-tertiary"
        />
        <.input
          type="search"
          name="q"
          value={@q}
          placeholder="Search"
          aria-label="Search"
          phx-debounce="200"
          autocomplete="off"
          class="input input-sm h-9 w-56 bg-surface-3 pl-8 text-[13px]"
        />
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

  @doc """
  A label's first letter in a tile: dark and square for a record, round for a person, outlined
  for a workspace member; `:lg` is the large one heading a record's page.
  """
  attr :label, :string, required: true
  attr :shape, :atom, default: :square, values: [:square, :round, :outline]
  attr :size, :atom, default: :sm, values: [:sm, :lg]

  def initial(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "inline-grid shrink-0 place-items-center font-medium",
        @shape == :square && "bg-fg text-canvas",
        @shape == :round && "rounded-full border border-line-soft bg-surface-1 text-fg-secondary",
        @shape == :outline && "rounded border border-line-soft text-fg-secondary",
        @size == :lg && "size-12 text-[20px]",
        @size == :lg && @shape == :square && "rounded-[10px]",
        @size == :sm && @shape == :square && "size-5 rounded text-[10px]",
        @size == :sm && @shape == :round && "size-6 text-[10px]",
        @size == :sm && @shape == :outline && "size-[18px] text-[9px]"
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
    <section class="rounded-[8px] border border-line-faint bg-surface-3 p-4">
      <h2 class="mb-3 text-[14px] font-medium">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc false
  @spec first_letter(term()) :: String.t()
  def first_letter(label) do
    case label |> to_string() |> String.trim() |> String.first() do
      nil -> "·"
      letter -> String.upcase(letter)
    end
  end

  @doc """
  A record's page, inside a `flush` `Layouts.crm`: a column of its fields beside its tabs. The
  column starts with the record's initial, its name (`#record-title`, drawn large; the page's
  heading is the title's breadcrumb in `Layouts.crm`), whether it is in the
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
        class="flex min-w-0 flex-[1_1_340px] flex-col gap-5 border-b border-line-faint px-4 py-6 md:max-w-[400px] md:border-r md:border-b-0"
      >
        <div class="flex flex-col items-start gap-2.5 px-2">
          <.initial label={@name} shape={@shape} size={:lg} />
          <p
            id="record-title"
            class="max-w-full text-[24px] font-medium leading-tight break-words tracking-[-.01em]"
          >
            {@name}
          </p>
          <span :if={@deleted} id="record-in-trash" class="badge badge-error">In the trash</span>
          <span :if={@meta} class="text-[12px] text-fg-tertiary">{@meta}</span>
        </div>
        {render_slot(@aside)}
      </aside>
      <section class="flex min-w-0 flex-[999_1_520px] flex-col">{render_slot(@inner_block)}</section>
    </div>
    """
  end

  @doc "A record's fields, as label and value rows under a heading."
  attr :heading, :string, default: "Fields"

  slot :field, required: true do
    attr :label, :string, required: true
    attr :icon, :string, doc: "a `hero-*` icon before the label"
  end

  def fields(assigns) do
    ~H"""
    <div class="flex flex-col">
      <.group_label class="px-2 pb-1.5">{@heading}</.group_label>
      <dl class="flex flex-col">
        <div :for={field <- @field} class={field_row()}>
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

  # A row of `fields/1` and `preview/1`: the label beside the value. Each writes its own loop,
  # since slot entries handed on to another component are not re-rendered when they change.
  defp field_row,
    do:
      "grid min-h-9 grid-cols-[9.5rem_minmax(0,1fr)] items-start gap-3 rounded-[6px] px-2 py-2 hover:bg-surface-2"

  @doc """
  A record opened in a panel beside a list, as the canvas's list pages open one: its initial and
  name, a link to its page and one that closes the panel, its fields, and sections of what
  relates to it. On a phone it stacks under the list.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "what the panel holds, for screen readers"
  attr :name, :string, required: true
  attr :shape, :atom, default: :square, values: [:square, :round]
  attr :links, :any, default: nil
  attr :base, :string, default: nil
  attr :open, :string, required: true, doc: "the record's page"
  attr :close, :string, required: true, doc: "the list's path without the panel"
  attr :deleted, :boolean, default: false, doc: "the record is in the trash"

  slot :field, required: true do
    attr :label, :string, required: true
    attr :icon, :string
  end

  slot :calculation

  slot :section do
    attr :label, :string, required: true
    attr :count, :integer
  end

  def preview(assigns) do
    ~H"""
    <aside
      id={@id}
      aria-label={@label}
      class="min-w-0 flex-[1_1_400px] overflow-hidden border-l border-line-soft bg-surface-3 md:max-w-[440px]"
    >
      <header class="flex items-center gap-2.5 border-b border-line-faint px-5 py-3">
        <.initial label={@name} shape={@shape} />
        <h2 class="min-w-0 flex-1 truncate text-[16px] font-medium">{@name}</h2>
        <span :if={@deleted} id="preview-in-trash" class="badge badge-error">In the trash</span>
        <.link
          id="preview-open"
          navigate={@open}
          class="btn btn-ghost btn-sm btn-square"
          aria-label="Open the full page"
        >
          <.icon name="hero-arrow-top-right-on-square" />
        </.link>
        <.link
          id="preview-close"
          patch={@close}
          class="btn btn-ghost btn-sm btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" />
        </.link>
      </header>
      <CrmWeb.Live.DirectoryRecord.controls :if={@links} links={@links} base={@base} preview />
      <div class="flex flex-col px-3 py-4">
        <.group_label class="px-2 pb-1.5">Fields</.group_label>
        <dl class="flex flex-col">
          <div :for={field <- @field} class={field_row()}>
            <dt class="flex items-center gap-2 text-fg-tertiary">
              <.icon :if={field[:icon]} name={field.icon} class="size-4 shrink-0" />
              <span :if={!field[:icon]} class="w-4 shrink-0" />
              {field.label}
            </dt>
            <dd class="min-w-0 break-words">{render_slot(field)}</dd>
          </div>
        </dl>
      </div>
      {render_slot(@calculation)}
      <section
        :for={section <- @section}
        class="flex flex-col gap-2 border-t border-line-faint px-5 py-4"
      >
        <.group_label>
          {section.label}
          <span :if={section[:count]} class="tabular-nums">{section.count}</span>
        </.group_label>
        {render_slot(section)}
      </section>
    </aside>
    """
  end

  @doc "A square mark of how something stands: lime once it is live or done, coral when it failed."
  attr :tone, :atom, default: :idle, values: [:live, :busy, :error, :idle]

  def status_dot(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "size-1.5 shrink-0",
        @tone == :live && "bg-accent-ink",
        @tone == :busy && "bg-fg-secondary",
        @tone == :error && "bg-error-ink",
        @tone == :idle && "bg-line-strong"
      ]}
    />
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
      <.group_label class="px-2 pb-1">
        {@label} <span class="tabular-nums">{@count}</span>
      </.group_label>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "A short label over a group: 12px, medium, in the tertiary ink, as the canvas sets one."
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def group_label(assigns) do
    ~H"""
    <p class={[
      "text-[12px] font-medium text-fg-tertiary",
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
    <div id={@id} class={["rounded-[8px] border border-line-faint bg-surface-3", @class]} {@rest}>
      {render_slot(@inner_block)}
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
      class="rounded-[8px] border border-dashed border-line-soft px-4 py-8 text-center eh-body text-fg-tertiary"
    >
      {render_slot(@inner_block)}
    </p>
    """
  end
end
