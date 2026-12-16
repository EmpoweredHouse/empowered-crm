defmodule CrmWeb.DirectoryComponents do
  @moduledoc "Compact directory controls and recursive filter editor."
  use CrmWeb, :html
  alias CrmWeb.DirectoryControls, as: Controls

  defp workspace_name(view) do
    # Put the random half first and retain every bit, even across catalogue pages.
    <<first::binary-size(8), last::binary>> = Ecto.UUID.dump!(view.workspace_view_id)
    code = Base.url_encode64(last <> first, padding: false)
    "View #{code} · revision #{view.revision}"
  end

  defp summary(nil, _), do: "Definition unavailable. Its fields and filters are hidden."

  defp summary(json, labels) do
    d = Jason.decode!(json)

    columns =
      Enum.map_join(d["columns"], ", ", fn
        "metric:" <> _ = key -> Map.fetch!(labels, key)
        "custom:" <> id -> Map.fetch!(labels, id)
        key -> Controls.label(key)
      end)

    direction = if d["dir"] == "asc", do: "ascending", else: "descending"

    "Columns: #{columns}. Sort: #{Controls.label(d["sort"])}, #{direction}. Filters: #{conditions(d["filter"])}."
  end

  defp conditions(nil), do: "none"
  defp conditions(%{"field" => key}), do: Controls.label(key) <> " is missing"

  defp conditions(group) do
    [{join, children}] = Map.to_list(group)
    "(" <> Enum.map_join(children, " #{join} ", &conditions/1) <> ")"
  end

  defp confirm_label(%{operation: "publish"}, true), do: "Retry original submission"
  defp confirm_label(%{operation: "publish"}, false), do: "Publish view"

  defp confirm_label(submission, retry) do
    action =
      if submission.operation == "withdraw",
        do: "Withdraw permanently",
        else: "Confirm replacement"

    if retry, do: "Retry " <> action, else: action
  end

  @spec search(map()) :: Phoenix.LiveView.Rendered.t()
  def search(assigns) do
    ~H"""
    <form
      method="post"
      id={@id <> "-search"}
      phx-change="directory:search"
      phx-submit="directory:search"
      phx-auto-recover="ignore"
      autocomplete="off"
      class="relative min-w-0 max-sm:order-last max-sm:w-full sm:w-60"
    >
      <.icon
        name="hero-magnifying-glass"
        class="pointer-events-none absolute top-2.5 left-2.5 z-1 size-4 text-fg-tertiary"
      />
      <input
        type="search"
        class="input input-sm h-9 w-full rounded-lg bg-surface-3 pl-8 text-[13px]"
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
    """
  end

  @spec controls(map()) :: Phoenix.LiveView.Rendered.t()
  def controls(assigns) do
    ~H"""
    <section
      id={@id}
      aria-label="Directory controls"
      class="directory flex flex-wrap items-center gap-2"
      phx-hook="Directory"
      data-panel={@panel}
    >
      <div :if={match?(%{names: _}, @saved)} class="flex max-w-full flex-wrap items-center gap-2">
        <button
          id="workspace-menu"
          class="btn btn-sm btn-ghost"
          phx-click="workspace:menu"
          aria-expanded={to_string(!is_nil(@shared))}
        >
          <.icon name="hero-user-group" class="size-4" /> Workspace views
        </button>
        <span :if={@controls.workspace} class="text-sm" id="workspace-current">
          {workspace_name(@controls.workspace)}
          <strong :if={Controls.changed?(@controls)}> · Local changes</strong>
        </span>
      </div>
      <%!-- LiveView matches the old form by ID and phx-change before the menu reopens. --%>
      <form :if={!@submission} id="workspace-review" phx-change="workspace:recover" hidden></form>
      <section
        :if={@shared}
        id="workspace-views"
        aria-label="Workspace views"
        class="mb-3 w-full space-y-2 rounded-lg border border-line-soft bg-surface-3 p-3 text-sm"
      >
        <div class="flex flex-wrap items-center gap-2">
          <button
            :for={view <- @shared.views}
            :if={@shared.open}
            class="btn btn-sm h-auto max-w-full flex-wrap whitespace-normal py-2"
            phx-click="workspace:open"
            phx-value-id={view.workspace_view_id}
            phx-value-revision={view.revision}
            aria-pressed={to_string(@controls.workspace == view)}
          >
            Open {workspace_name(view)}
          </button>
          <button
            :if={@shared.page > 1}
            class="btn btn-sm"
            phx-click="workspace:page"
            phx-value-step="-1"
          >Previous views</button>
          <button :if={@shared.more} class="btn btn-sm" phx-click="workspace:page" phx-value-step="1">More views</button>
          <button
            :if={
              @shared.publish && !@paused &&
                (Controls.changed?(@controls) || @shared.selected != @shared.original)
            }
            id="workspace-publish"
            class="btn btn-sm btn-primary"
            phx-click="workspace:publish"
          >Publish current view</button>
        </div>
        <div
          :if={
            (@shared.pinned != [] || @shared.fields != [] || @shared.cursor != "start" ||
               @shared.next_cursor) &&
              (@shared.publish || @shared.revise) &&
              !@paused
          }
          class="flex flex-wrap items-center gap-2"
        >
          <span>Shared columns only · values unavailable</span>
          <div :if={@shared.pinned != []} class="flex w-full flex-wrap items-center gap-2">
            <span>Selected on other pages</span>
            <button
              :for={field <- @shared.pinned}
              class="btn btn-sm btn-primary h-auto max-w-full whitespace-normal break-all py-2"
              phx-click="workspace:field"
              phx-value-id={field.field_id}
              aria-pressed="true"
              aria-label={"Remove #{field.name || "unavailable field"}"}
            >{field.name || "Unavailable field"} ×</button>
          </div>
          <button
            :for={field <- @shared.fields}
            class="btn btn-sm h-auto max-w-full whitespace-normal break-all py-2 aria-pressed:btn-primary"
            phx-click="workspace:field"
            phx-value-id={field.field_id}
            aria-pressed={to_string(field.field_id in @shared.selected)}
          >{field.name}</button>
          <button
            :if={@shared.cursor != "start"}
            class="btn btn-sm"
            phx-click="workspace:fields"
            phx-value-cursor="start"
          >First fields</button>
          <button
            :if={@shared.next_cursor}
            class="btn btn-sm"
            phx-click="workspace:fields"
            phx-value-cursor={@shared.next_cursor}
          >More fields</button>
        </div>
        <p>Everyone opens these views with their own permissions. Layouts stay personal.</p>
        <div
          :for={target <- @shared.targets}
          :if={!@controls.workspace || @controls.workspace == target}
          class="flex flex-wrap items-center gap-2"
        >
          <span>Your {workspace_name(target)}</span>
          <button
            :if={
              @shared.revise && !@paused &&
                (Controls.changed?(@controls) || @shared.selected != @shared.original)
            }
            class="btn btn-sm"
            phx-click="workspace:revise"
            aria-label={"#{if @controls.workspace, do: "Update shared view", else: "Replace with current view"} · #{workspace_name(target)}"}
            phx-value-id={target.workspace_view_id}
            phx-value-revision={target.revision}
          >
            {if @controls.workspace, do: "Update shared view", else: "Replace with current view"}
          </button>
          <button
            :if={@shared.withdraw}
            class="btn btn-sm btn-ghost"
            phx-click="workspace:withdraw"
            aria-label={"Withdraw #{workspace_name(target)}"}
            phx-value-id={target.workspace_view_id}
            phx-value-revision={target.revision}
          >Withdraw</button>
        </div>
        <form
          :if={@submission}
          id="workspace-review"
          phx-change="workspace:recover"
          phx-submit="workspace:confirm"
          class="space-y-2"
        >
          <input type="hidden" name="submission" value={@submission.token} />
          <div :if={@submission.target}>
            <strong>{workspace_name(@submission.target)}</strong>
            <p>Current definition · {summary(@submission.definition, @submission.labels)}</p>
          </div>
          <p :if={@submission.proposed}>
            Proposed definition · {summary(@submission.proposed, @submission.labels)}
          </p>
          <p role="status">
            <%= case @submission.operation do %>
              <% "publish" -> %>
                Share the current columns, sort and missing-field filters with the workspace?
              <% "revise" -> %>
                Replace the entire definition with the current columns, sort and filters? Removing restrictions may show more records to everyone who opens it.
              <% "withdraw" -> %>
                Permanently withdraw this view for everyone? This cannot be undone.
            <% end %>
          </p>
          <button
            id="workspace-confirm"
            class="btn btn-sm btn-primary"
            type="submit"
            aria-label={
              @submission.target &&
                "#{confirm_label(@submission, @shared_error)} · #{workspace_name(@submission.target)}"
            }
          >
            {confirm_label(@submission, @shared_error)}
          </button>
          <button type="button" class="btn btn-sm" phx-click="workspace:cancel">Cancel</button>
        </form>
        <p :if={@shared_error} role="alert">
          Couldn’t confirm this change. Check your access and the latest revision. Only active records with no search, company selection or literal values can be shared. Apply any unfinished filters first.
        </p>
      </section>
      <nav
        :if={match?(%{names: _}, @saved)}
        aria-label="Private views"
        class="mr-auto flex max-w-full flex-wrap items-center gap-1"
      >
        <button :if={map_size(@saved.names) > 0} class="btn btn-sm btn-ghost" phx-click="views:all">
          {if @controls.kind == :company, do: "All companies", else: "All people"}
        </button>
        <button
          :for={{id, name} <- Enum.sort_by(@saved.names, &elem(&1, 1))}
          data-view-id={id}
          phx-click="views:open"
          phx-value-id={id}
          aria-pressed={to_string(@controls.revision != nil and id == @saved.selected)}
          class="btn btn-sm max-w-full aria-pressed:btn-active"
        >
          <.icon name="hero-lock-closed" class="size-3.5 shrink-0" /><span class="truncate">{name}</span>
        </button>
        <button
          :if={!@paused && @panel != "filters"}
          id="views-new"
          class="btn btn-sm btn-ghost"
          phx-click="views:new"
          aria-expanded={to_string(@panel == "new")}
        >+ Save as new view</button>
        <button
          :if={@controls.revision && @panel != "filters"}
          id="views-update"
          class="btn btn-sm btn-ghost"
          phx-click="views:update"
          aria-expanded={to_string(@panel == "update")}
        >Update view</button>
        <button
          :if={@saved.selected && (@controls.revision || @paused)}
          id="views-delete"
          class="btn btn-sm btn-ghost"
          phx-click="views:delete"
          aria-expanded={to_string(@panel == "delete")}
        >Delete selected view</button>
      </nav>
      <p :if={@view_error} role="alert" class="text-sm text-error">
        View unavailable. Check the name and your access, or reload for the latest version.
      </p>
      <div
        :if={@repair}
        id="view-repair"
        role="alert"
        class="mb-3 rounded-lg border border-line-soft bg-surface-3 p-3"
      >
        <strong class="break-all">“{@saved.names[@repair]}” needs repair.</strong>
        <p>
          Removing unavailable filters or company restrictions may show more records. We’ll hide unavailable columns and reset the sort if needed. If the grouping or calendar date is unavailable, we’ll return to the table.
        </p>
        <button id="view-confirm" phx-click="views:confirm" class="btn btn-sm">Remove unavailable fields and save</button>
        <button id="view-cancel" phx-click="views:cancel" class="btn btn-sm btn-ghost">Cancel</button>
      </div>
      <div :if={@paused} id="directory-paused" class="flex flex-wrap items-center gap-2" role="alert">
        <p class="mr-auto">
          <strong>List paused.</strong>
          <%= cond do %>
            <% match?(%{temporary: false}, @saved) -> %>
              We can’t read your saved views. The default list may show more records. Your saved views will stay unchanged.
            <% match?(%{names: names} when map_size(names) > 0, @saved) -> %>
              Check access or reset the list. If the link expired, reopen a saved view above.
            <% true -> %>
              Check your access and retry.
          <% end %>
        </p>
        <button id="directory-retry" phx-click="directory-retry" class="btn btn-sm">Retry</button>
        <button
          :if={match?(%{temporary: false}, @saved)}
          id="directory-default"
          phx-click="directory-default"
          class="btn btn-sm"
        >Use default list temporarily</button>
        <button
          :if={!match?(%{temporary: false}, @saved)}
          id="directory-reset"
          phx-click="directory-reset"
          class="btn btn-sm"
        >Reset</button>
      </div>
      <div
        :if={!@paused && match?(%{temporary: true}, @saved)}
        id="views-off"
        role="status"
        class="mb-2 flex flex-wrap items-center gap-2"
      >
        Saved views are off for this visit.
        <button id="directory-retry" phx-click="directory-retry" class="btn btn-sm">Retry saved views</button>
      </div>
      <div :if={!@paused} class="flex flex-wrap items-center gap-2">
        <div
          role="group"
          aria-label="Layout"
          class="directory-layout inline-flex max-w-full flex-wrap overflow-hidden rounded-md border border-line-soft"
        >
          <button
            id="layout-table"
            class="btn btn-sm"
            phx-click="directory:layout"
            phx-value-layout="table"
            aria-pressed={to_string(@controls.layout == "table")}
          ><.icon name="hero-table-cells" class="size-4" /> Table</button>
          <button
            :if={@opts.grouping}
            id="layout-board"
            class="btn btn-sm"
            phx-click="directory:layout"
            phx-value-layout="board"
            phx-value-grouping={@opts.grouping}
            aria-pressed={to_string(@controls.layout == "board")}
            aria-label={"Board by " <> Controls.label(@opts.grouping)}
          ><.icon name="hero-view-columns" class="size-4" /> Board</button>
          <button
            id="layout-calendar"
            class="btn btn-sm"
            phx-click="directory:layout"
            phx-value-layout="calendar"
            phx-value-date_field={@controls.date_field || "added"}
            aria-pressed={to_string(@controls.layout == "calendar")}
          ><.icon name="hero-calendar" class="size-4" /> Calendar</button>
        </div>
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
          class="flex max-w-full flex-wrap items-center gap-1"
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
            {summary(@controls.filter, filter_labels(@opts, @companies), @controls.kind)}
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
        class="w-full rounded-lg border border-line-soft bg-surface-3 p-3 shadow-sm"
      >
        <form
          :if={@panel in ["new", "update"]}
          id="view-save"
          method="post"
          phx-submit="views:save"
          phx-auto-recover="ignore"
          autocomplete="off"
          class="flex flex-wrap items-center gap-2"
        >
          <p id="view-warning" class="basis-full text-sm">
            Keep personal data out of names and filters. Erasing another person won’t remove what you type. Only you can open this view. It stays encrypted until you delete it or your data is erased. Search stays temporary.
          </p>
          <input
            class="input input-sm min-w-0"
            name="name"
            required
            maxlength="160"
            aria-label="View name"
            aria-describedby="view-warning"
            placeholder="View name"
            value={if @panel == "update", do: @saved.names[@saved.selected], else: ""}
          />
          <button type="submit" class="btn btn-primary btn-sm">Save view</button>
          <button type="button" class="btn btn-sm btn-ghost" phx-click="views:cancel">Cancel</button>
        </form>
        <div :if={@panel == "delete"} class="flex flex-wrap items-center gap-2">
          <span class="break-all">Delete “{@saved.names[@saved.selected]}”?</span>
          <button
            id="view-delete-confirm"
            class="btn btn-sm btn-error"
            phx-click="views:delete-confirm"
          >Delete view</button>
          <button class="btn btn-sm btn-ghost" phx-click="views:cancel">Cancel</button>
        </div>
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
        <%= cond do %>
          <% @node.field in ["icp","industry_id"] -> %>
            <select
              class="select select-sm max-w-full"
              name={@prefix <> "[value]"}
              aria-label={Controls.label(@node.field)}
              required
            >
              {Phoenix.HTML.Form.options_for_select(
                [
                  {"Choose…", ""}
                  | if(@node.field == "icp",
                      do: [{"Yes", "true"}, {"No", "false"}],
                      else: @opts.industries
                    )
                ],
                @node.value
              )}
            </select>
          <% @opts.picker && @node.field == "company_id" -> %>
            <select
              class="select select-sm max-w-full"
              name={@prefix <> "[value]"}
              aria-label="Company"
            >
              {Phoenix.HTML.Form.options_for_select(
                [{"Select company", ""} | choices(@choices, @node.value, @companies)],
                @node.value
              )}
            </select>
          <% true -> %>
            <input
              aria-label="Value"
              name={@prefix <> "[value]"}
              value={@node.value}
              maxlength="256"
              placeholder={if @node.field == "annual_revenue", do: "Amount", else: "Value"}
              inputmode={%{"annual_revenue" => "decimal", "employee_count" => "numeric"}[@node.field]}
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

  @spec results(map()) :: Phoenix.LiveView.Rendered.t()
  def results(%{controls: %{kind: :company, layout: "table"}} = assigns),
    do: CrmWeb.CompanyTableComponents.table(assigns)

  def results(%{controls: %{layout: "table"}} = assigns) do
    CrmWeb.CoreComponents.table(assigns)
  end

  def results(%{controls: %{layout: "calendar"}} = assigns) do
    other = Enum.sum_by(assigns.calendar.others, fn {_, rows} -> length(rows) end)

    assigns =
      assign(assigns,
        other: other,
        count: length(assigns.rows) - other - length(assigns.calendar.undated)
      )

    ~H"""
    <section
      id="directory-calendar"
      class="directory @container text-sm"
      aria-label="Directory calendar"
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <button
            id="calendar-previous"
            class="btn btn-sm"
            aria-label="Previous month"
            phx-click="directory:month"
            phx-value-step="-1"
            disabled={@controls.month == ~D[0001-01-01]}
          >
            <.icon name="hero-chevron-left" class="size-4" />
          </button>
          <h2 class="min-w-32 text-center font-medium" id="calendar-title">
            {Calendar.strftime(@controls.month, "%B %Y")}
          </h2>
          <button
            id="calendar-next"
            class="btn btn-sm"
            aria-label="Next month"
            phx-click="directory:month"
            phx-value-step="1"
            disabled={@controls.month == ~D[9999-12-01]}
          >
            <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </div>
        <div role="group" aria-label="Calendar date" class="flex items-center gap-1">
          <button
            :for={field <- ~w(added changed)}
            id={"calendar-" <> field}
            class="btn btn-sm"
            phx-click="directory:layout"
            phx-value-layout="calendar"
            phx-value-date_field={field}
            aria-pressed={to_string(@controls.date_field == field)}
          >
            <.icon :if={@controls.date_field == field} name="hero-check" class="size-4" />
            {Controls.label(field)}
          </button>
        </div>
      </div>
      <p class="my-3 text-xs text-fg-secondary" role="status" aria-atomic="true">
        {Controls.label(@controls.date_field)} in UTC · Page {@controls.page} only · {Calendar.strftime(
          @controls.month,
          "%B %Y"
        )} ({@count}) · Other months ({@other}) · Undated ({length(@calendar.undated)})
      </p>
      <section id="calendar-month" aria-labelledby="calendar-title">
        <p
          :if={@count == 0}
          class="rounded-lg border border-dashed border-line-soft p-4 text-center text-fg-secondary"
        >
          No records this month on this page
        </p>
        <div
          :if={@count > 0}
          class="grid gap-px overflow-hidden rounded-lg border border-line-soft bg-line-soft @3xl:grid-cols-7"
        >
          <div
            :for={weekday <- ~w(Mon Tue Wed Thu Fri Sat Sun)}
            aria-hidden="true"
            class="hidden bg-surface-2 p-2 text-xs text-fg-secondary @3xl:block"
          >
            {weekday}
          </div>
          <div
            :for={_ <- List.duplicate(nil, Date.day_of_week(@controls.month) - 1)}
            aria-hidden="true"
            class="hidden bg-surface-2 @3xl:block"
          />
          <div
            :for={date <- @calendar.dates}
            class={[
              "min-w-0 bg-surface-1 p-2 @3xl:min-h-20",
              !Map.has_key?(@calendar.days, date) && "hidden @3xl:block"
            ]}
          >
            <h3 class="text-xs font-medium text-fg-secondary">
              <time datetime={Date.to_iso8601(date)}>
                <span class="@3xl:sr-only">{Calendar.strftime(date, "%A, %B")} </span>{date.day}
              </time>
            </h3>
            <.entries
              rows={Map.get(@calendar.days, date, [])}
              row_id={@row_id}
              name={hd(@col)}
              action={@action}
            />
          </div>
          <div
            :for={_ <- List.duplicate(nil, 7 - Date.day_of_week(@calendar.dates.last))}
            aria-hidden="true"
            class="hidden bg-surface-2 @3xl:block"
          />
        </div>
      </section>
      <div class="mt-4 grid gap-3 @2xl:grid-cols-2">
        <section id="calendar-other" class="min-w-0 rounded-lg border border-line-soft p-3">
          <h2 class="font-medium">Other months ({@other})</h2>
          <p :if={@other == 0} class="mt-2 text-xs text-fg-secondary">No other dates on this page</p>
          <div :for={{date, records} <- @calendar.others}>
            <h3 class="mt-3 text-xs text-fg-secondary">
              <time datetime={Date.to_iso8601(date)}>{Calendar.strftime(date, "%B %-d, %Y")}</time>
            </h3>
            <.entries rows={records} row_id={@row_id} name={hd(@col)} action={@action} />
          </div>
        </section>
        <section id="calendar-undated" class="min-w-0 rounded-lg border border-line-soft p-3">
          <h2 class="font-medium">Undated ({length(@calendar.undated)})</h2>
          <p :if={@calendar.undated == []} class="mt-2 text-xs text-fg-secondary">
            No undated records on this page
          </p>
          <.entries rows={@calendar.undated} row_id={@row_id} name={hd(@col)} action={@action} />
        </section>
      </div>
    </section>
    """
  end

  def results(assigns) do
    assigns =
      assign(assigns,
        groups: groups(assigns.rows, assigns.controls.grouping, assigns.companies),
        fields: Enum.reject(tl(assigns.col), &(&1[:sort] == assigns.controls.grouping))
      )

    ~H"""
    <div id="directory-board">
      <p class="mb-3 text-xs text-fg-secondary" role="status">
        Grouped by <strong>{Controls.label(@controls.grouping)}</strong>
        · Page {@controls.page} · {length(@groups)} {if length(@groups) == 1,
          do: "group",
          else: "groups"} · Counts on this page only
      </p>
      <div
        role="region"
        aria-label="Board columns"
        tabindex="0"
        class="relative grid gap-3 overflow-x-auto pb-3 focus-visible:outline-2 sm:grid-flow-col sm:auto-cols-[17.25rem]"
      >
        <section
          :for={group <- @groups}
          id={group.id}
          aria-labelledby={group.id <> "-title"}
          class="min-w-0 rounded-lg bg-surface-2 p-2"
        >
          <h2
            id={group.id <> "-title"}
            class="mb-2 flex items-center gap-2 px-1 py-1 text-sm font-medium"
          >
            <span class={[
              "size-2 shrink-0 rounded-full",
              if(group.key, do: "bg-fg", else: "border border-line-strong")
            ]} />
            <span class="min-w-0 [overflow-wrap:anywhere]">
              {group.label}
              <span :if={group.duplicate} class="block text-xs font-normal text-fg-secondary">{group.key}</span>
            </span>
            <span class="ml-auto rounded-md border border-line-soft px-1.5 text-xs tabular-nums">
              {length(group.rows)}<span class="sr-only"> on this page</span>
            </span>
          </h2>
          <p
            :if={group.rows == []}
            class="rounded-lg border border-dashed border-line-soft p-3 text-center text-xs text-fg-secondary"
          >
            No records on this page
          </p>
          <div class="space-y-2">
            <article
              :for={row <- group.rows}
              id={@row_id.(row)}
              class="rounded-lg border border-line-faint bg-surface-3 p-3 text-[13px] shadow-xs hover:border-line-strong focus-within:border-line-strong"
            >
              <h3 class="[&_a]:max-w-full [&_a]:rounded-sm [&_a:focus-visible]:outline-2">
                {render_slot(hd(@col), row)}
              </h3>
              <dl :if={@fields != []} class="mt-2 space-y-1.5 text-xs">
                <div :for={field <- @fields} class="flex items-baseline justify-between gap-2">
                  <dt class="shrink-0 text-fg-secondary">{field.label}</dt>
                  <dd class="min-w-0 text-right tabular-nums [overflow-wrap:anywhere] empty:after:content-['—']">
                    {render_slot(field, row)}
                  </dd>
                </div>
              </dl>
              <div :if={@action != []} class="mt-2 flex flex-wrap gap-1">
                {render_slot(@action, row)}
              </div>
            </article>
          </div>
        </section>
      </div>
    </div>
    """
  end

  defp entries(assigns) do
    ~H"""
    <article
      :for={row <- @rows}
      id={@row_id.(row)}
      class="mt-1 rounded-md bg-surface-2 p-1.5 text-xs hover:bg-surface-3 [&_a]:max-w-full [&_a]:rounded-sm"
    >
      {render_slot(@name, row)}
      <div :if={@action != []} class="mt-1 flex flex-wrap gap-1">{render_slot(@action, row)}</div>
    </article>
    """
  end

  defp groups(rows, field, companies) do
    key = fn row -> group_key(row, field, companies) end
    buckets = Enum.group_by(rows, key)
    keys = Enum.reject(Enum.uniq(Enum.map(rows, key)), &is_nil/1) ++ [nil]
    labels = Map.new(keys, &{&1, group_label(&1, field, companies)})
    counts = Enum.frequencies(Map.values(labels))

    for id <- keys do
      %{
        key: id,
        id:
          if(id,
            do: "directory-group-" <> Base.url_encode64(id, padding: false),
            else: "directory-ungrouped"
          ),
        label: labels[id],
        duplicate: id != nil and counts[labels[id]] > 1,
        rows: Map.get(buckets, id, [])
      }
    end
  end

  defp group_key(row, "owner", _), do: row.account_owner_id

  defp group_key(row, "company", companies),
    do: if(Map.has_key?(companies, row.company_id), do: row.company_id)

  defp group_label(nil, _, _), do: "Ungrouped"
  defp group_label(id, "owner", _), do: id
  defp group_label(id, "company", companies), do: Map.fetch!(companies, id)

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

  defp filter_labels(%{industries: choices}, _),
    do: Map.new(choices, fn {path, id} -> {id, path} end)

  defp filter_labels(_, companies), do: companies

  defp summary(%{children: children, join: join}, labels, kind),
    do:
      "(" <>
        Enum.map_join(children, " " <> String.upcase(join) <> " ", &summary(&1, labels, kind)) <>
        ")"

  defp summary(node, labels, kind) do
    company = kind == :person && node.field == "company_id"
    field = if company, do: "Company", else: Controls.label(node.field)

    value =
      cond do
        company or node.field == "industry_id" -> labels[node.value]
        node.field == "icp" -> %{"true" => "Yes", "false" => "No"}[node.value]
        true -> node.value
      end

    Enum.join([field, Controls.label(node.op), value, node.currency], " ") |> String.trim()
  end
end
