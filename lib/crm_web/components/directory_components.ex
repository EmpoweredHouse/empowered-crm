defmodule CrmWeb.DirectoryComponents do
  @moduledoc "Compact directory controls and recursive filter editor."
  use CrmWeb, :html
  alias CrmWeb.DirectoryControls, as: Controls

  @spec controls(map()) :: Phoenix.LiveView.Rendered.t()
  def controls(assigns) do
    ~H"""
    <section
      id={@id}
      aria-label="Directory controls"
      class="directory"
      phx-hook="Directory"
      data-panel={@panel}
    >
      <div :if={@paused} id="directory-paused" class="flex flex-wrap items-center gap-2" role="alert">
        <p class="mr-auto">
          <strong>List paused.</strong> Check your access or reset an expired or invalid view.
        </p>
        <button id="directory-retry" phx-click="directory-retry" class="btn btn-sm">Retry</button>
        <button id="directory-reset" phx-click="directory-reset" class="btn btn-sm">Reset</button>
      </div>
      <div :if={!@paused} class="flex flex-wrap items-center gap-2">
        <form
          method="post"
          id={@id <> "-search"}
          phx-change="directory:search"
          phx-submit="directory:search"
          phx-auto-recover="ignore"
          autocomplete="off"
          class="relative min-w-0 basis-full sm:max-w-72 sm:flex-1"
        >
          <.icon
            name="hero-magnifying-glass"
            class="absolute top-2 left-2.5 z-1 size-4 text-fg-tertiary"
          />
          <input
            type="search"
            class="input input-sm w-full pl-8"
            name="q"
            aria-invalid={to_string(@search_error)}
            aria-describedby={@search_error && @id <> "-limit"}
            value={@controls.q}
            maxlength="128"
            aria-label="Search directory"
            phx-debounce="300"
            placeholder={
              if @controls.kind == :company,
                do: "Search company names",
                else: "Name, email or job title"
            }
          />
          <p :if={@search_error} id={@id <> "-limit"} role="alert" class="text-xs text-error">
            Shorten the search to 128 bytes. Results are unchanged.
          </p>
        </form>
        <button
          id="directory-filter"
          phx-click="directory:panel"
          phx-value-panel="filters"
          aria-expanded={to_string(@panel == "filters")}
          class="btn btn-sm"
        >
          <.icon name="hero-funnel" class="size-4" /> Filter
        </button>
        <form
          :if={@opts.picker}
          method="post"
          id="people-filter"
          phx-auto-recover="ignore"
          autocomplete="off"
          phx-change="directory:company"
          class="min-w-0 max-w-44"
        >
          <select class="select select-sm" name="company" aria-label="Filter by company">
            {Phoenix.HTML.Form.options_for_select(
              [{"Every company", ""} | choices(@choices, @controls.company, @companies)],
              @controls.company || ""
            )}
          </select>
        </form>
        <button
          :if={@opts.picker}
          id="company-browse"
          class="btn btn-sm btn-ghost"
          phx-click="directory:panel"
          phx-value-panel="company"
          aria-label="Find a company"
          aria-expanded={to_string(@panel == "company")}
        ><.icon name="hero-magnifying-glass" class="size-4" /></button>
        <form
          method="post"
          phx-auto-recover="ignore"
          id="directory-sort"
          phx-change="directory:sort"
          class="flex items-center gap-1"
        >
          <label class="sr-only" for="directory-sort-key">Sort by</label>
          <select id="directory-sort-key" name="sort" class="select select-sm w-auto pr-8">
            {Phoenix.HTML.Form.options_for_select(
              for(key <- @opts.sorts, do: {"Sort: " <> Controls.label(key), key}),
              @controls.sort
            )}
          </select>
          <select name="dir" aria-label="Sort direction" class="select select-sm w-auto pr-8">
            {Phoenix.HTML.Form.options_for_select(
              [{"Ascending", "asc"}, {"Descending", "desc"}],
              @controls.dir
            )}
          </select>
        </form>
        <button
          id="directory-fields"
          phx-click="directory:panel"
          phx-value-panel="fields"
          class="btn btn-sm"
          aria-expanded={to_string(@panel == "fields")}
        >
          <.icon name="hero-view-columns" class="size-4" /> Fields
          <span class="text-fg-tertiary">{length(@controls.columns)}</span>
        </button>
        <button id="directory-reset" phx-click="directory-reset" class="btn btn-sm btn-ghost">Reset</button>
        <button id={@id <> "-trash"} class="btn btn-sm btn-ghost ml-auto" phx-click="directory:trash">
          <.icon name={if @controls.trash, do: "hero-arrow-left", else: "hero-trash"} class="size-4" />
          {if @controls.trash, do: "Back to the list", else: "Trash"}
        </button>
      </div>
      <div
        :if={@controls.filter || @controls.company || @controls.q != ""}
        class="mt-2 flex flex-wrap items-center gap-2 text-xs"
      >
        <button
          :if={@controls.q != ""}
          class="dir-chip"
          phx-click="directory:search"
          phx-value-q=""
          aria-label="Clear search"
        >
          Search · {@controls.q} ×
        </button>
        <button
          :if={@controls.company}
          class="dir-chip"
          phx-click="directory:company"
          phx-value-company=""
          aria-label="Clear company"
        >
          Company · {@companies[@controls.company]} ×
        </button>
        <span :if={@controls.filter} class="dir-chip items-center gap-1">
          <button
            class="min-w-0 cursor-pointer text-left"
            phx-click="directory:panel"
            phx-value-panel="filters"
          >
            {summary(@controls.filter, @companies, @controls.kind)}
          </button>
          <button
            phx-click="directory:clear"
            aria-label="Remove filter group"
            class="btn btn-xs btn-ghost"
          >×</button>
        </span>
      </div>
      <div
        :if={@panel}
        id="directory-panel"
        role="region"
        aria-label="List options"
        class="mt-3 rounded-lg border border-line-soft bg-surface-3 p-3 shadow-sm"
      >
        <div :if={@panel == "fields"} class="flex flex-wrap items-center gap-2">
          <strong class="mr-2">Visible fields</strong>
          <button
            :for={key <- @opts.columns}
            disabled={key == "name"}
            id={"column-" <> key}
            class="btn btn-sm"
            aria-pressed={to_string(key in @controls.columns)}
            phx-click="directory:column"
            phx-value-column={key}
          >
            <.icon :if={key in @controls.columns} name="hero-check" class="size-4" />{Controls.label(
              key
            )}
          </button>
          <button phx-click="directory:cancel" class="btn btn-sm btn-ghost ml-auto">Done</button>
        </div>
        <.lookup
          :if={
            @opts.picker &&
              (@panel == "company" || Enum.any?(Controls.nodes(@draft), &(&1[:field] == "company_id")))
          }
          id="directory-lookup"
          term={@lookup}
          error={@lookup_error}
          choices={@choices}
          page={@lookup_page}
        />
        <p :if={@panel == "company"} class="mt-1 text-xs text-fg-secondary">
          Choose a match in the company filter above.
        </p>
        <form
          :if={@panel == "filters"}
          method="post"
          phx-change="directory:edit"
          phx-submit="directory:apply"
          phx-auto-recover="ignore"
          autocomplete="off"
          id="directory-editor"
          phx-no-unused-field
        >
          <.group
            :if={@draft}
            node={@draft}
            depth={1}
            opts={@opts}
            choices={@choices}
            companies={@companies}
          />
          <p :if={@issue} role="alert" class="mt-2 text-sm text-error">{@issue}</p>
          <div class="mt-3 flex justify-end gap-2">
            <button type="button" class="btn btn-sm" phx-click="directory:cancel">Cancel</button>
            <button type="submit" class="btn btn-sm btn-primary" id="directory-apply">Apply</button>
          </div>
        </form>
      </div>
    </section>
    """
  end

  defp group(assigns) do
    ~H"""
    <fieldset
      id={"group-" <> @node.id}
      class="min-w-0 space-y-2 rounded-md border-l-2 border-line-soft bg-surface-1 p-2 sm:p-3"
    >
      <div class="flex flex-wrap items-center gap-2 text-xs font-medium">
        Match
        <select
          class="select select-sm w-auto pr-8"
          aria-label="Match rules"
          name={"filter[#{@node.id}][join]"}
        >
          {Phoenix.HTML.Form.options_for_select(
            [{"All · AND", "and"}, {"Any · OR", "or"}],
            @node.join
          )}
        </select>
        <button
          :if={@depth > 1}
          type="button"
          class="btn btn-xs btn-ghost ml-auto"
          phx-click="directory:remove"
          phx-value-id={@node.id}
        >Remove group</button>
      </div>
      <%= for child <- @node.children do %>
        <.group
          :if={child[:children]}
          node={child}
          depth={@depth + 1}
          opts={@opts}
          choices={@choices}
          companies={@companies}
        />
        <.rule
          :if={child[:field]}
          node={child}
          opts={@opts}
          choices={@choices}
          companies={@companies}
          removable={@depth > 1 || length(@node.children) > 1}
        />
      <% end %>
      <button
        type="button"
        class="btn btn-xs btn-ghost"
        phx-click="directory:rule"
        phx-value-id={@node.id}
      >+ Rule</button>
      <button
        :if={@depth < 4}
        type="button"
        class="btn btn-xs btn-ghost"
        phx-click="directory:group"
        phx-value-id={@node.id}
      >+ Group</button>
    </fieldset>
    """
  end

  defp rule(assigns) do
    assigns = assign(assigns, :prefix, "filter[#{assigns.node.id}]")

    ~H"""
    <div id={"rule-" <> @node.id} class="dir-rule flex flex-wrap items-center gap-2">
      <select
        aria-label="Field"
        class="select select-sm w-auto max-w-full pr-8"
        name={@prefix <> "[field]"}
      >
        {Phoenix.HTML.Form.options_for_select(
          for(
            k <- @opts.fields,
            do: {if(@opts.picker && k == "company_id", do: "Company", else: Controls.label(k)), k}
          ),
          @node.field
        )}
      </select>
      <select
        aria-label="Operator"
        class="select select-sm w-auto max-w-full pr-8"
        name={@prefix <> "[op]"}
      >
        {Phoenix.HTML.Form.options_for_select(
          for(op <- Controls.operators(@node.field), do: {Controls.label(op), op}),
          @node.op
        )}
      </select>
      <%= if @node.op != "unknown" do %>
        <%= if @opts.picker && @node.field == "company_id" do %>
          <select class="select select-sm max-w-full" name={@prefix <> "[value]"} aria-label="Company">
            {Phoenix.HTML.Form.options_for_select(
              [{"Select company", ""} | choices(@choices, @node.value, @companies)],
              @node.value
            )}
          </select>
        <% else %>
          <input
            aria-label="Value"
            name={@prefix <> "[value]"}
            value={@node.value}
            maxlength="256"
            placeholder={if @node.field == "annual_revenue", do: "Amount", else: "Value"}
            inputmode={if @node.field == "annual_revenue", do: "decimal"}
            class="input input-sm min-w-0 max-w-full sm:w-56"
          />
          <input
            :if={@node.field == "annual_revenue"}
            aria-label="Currency"
            name={@prefix <> "[currency]"}
            value={@node.currency}
            maxlength="3"
            placeholder="EUR"
            class="input input-sm w-20 uppercase"
          />
        <% end %>
      <% end %>
      <button
        :if={@removable}
        type="button"
        class="btn btn-sm btn-ghost"
        aria-label="Remove rule"
        phx-click="directory:remove"
        phx-value-id={@node.id}
      >×</button>
    </div>
    """
  end

  @spec lookup(map()) :: Phoenix.LiveView.Rendered.t()
  def lookup(assigns) do
    ~H"""
    <div class="mb-2 flex flex-wrap items-center gap-2">
      <form
        method="post"
        id={@id}
        phx-change="directory:lookup"
        phx-submit="directory:lookup"
        autocomplete="off"
        phx-auto-recover="ignore"
      >
        <input
          aria-label="Find companies by name"
          placeholder="Find companies by name"
          class="input input-sm"
          name="term"
          aria-invalid={to_string(@error)}
          aria-describedby={@error && @id <> "-limit"}
          maxlength="128"
          value={@term}
          phx-debounce="250"
        />
        <p :if={@error} id={@id <> "-limit"} role="alert" class="text-xs text-error">
          Shorten the search to 128 bytes. Results are unchanged.
        </p>
      </form>
      <span class="text-xs">Company options · page {@page} · {length(@choices)} shown</span>
      <button
        type="button"
        class="btn btn-xs"
        phx-click="directory:browse"
        phx-value-step="-1"
        disabled={@page == 1}
      >Previous</button>
      <button
        type="button"
        class="btn btn-xs"
        phx-click="directory:browse"
        phx-value-step="1"
        disabled={length(@choices) < 25 || @page == 1000}
      >Next</button>
    </div>
    """
  end

  @spec pages(map()) :: Phoenix.LiveView.Rendered.t()
  def pages(assigns) do
    ~H"""
    <nav aria-label="Directory pages" class="flex flex-wrap items-center justify-end gap-2 text-xs">
      <span role="status" class="mr-auto text-fg-secondary tabular-nums">Page {@controls.page} · {@count} shown</span>
      <button class="btn btn-sm" phx-click="directory:previous" disabled={@controls.page == 1}>Previous</button>
      <button class="btn btn-sm" phx-click="directory:next" disabled={!@more}>Next</button>
    </nav>
    """
  end

  defp choices(rows, id, labels) do
    if labels[id] && !Enum.any?(rows, &(elem(&1, 1) == id)),
      do: [{labels[id], id} | rows],
      else: rows
  end

  defp summary(%{children: children, join: join}, labels, kind),
    do:
      "(" <>
        Enum.map_join(children, " " <> String.upcase(join) <> " ", &summary(&1, labels, kind)) <>
        ")"

  defp summary(node, labels, kind) do
    company = kind == :person && node.field == "company_id"
    field = if company, do: "Company", else: Controls.label(node.field)
    value = if company, do: labels[node.value], else: node.value
    Enum.join([field, Controls.label(node.op), value, node.currency], " ") |> String.trim()
  end
end
