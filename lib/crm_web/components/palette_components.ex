defmodule CrmWeb.PaletteComponents do
  @moduledoc "The workspace search dialog. Only permitted choices are rendered."

  use CrmWeb, :html

  @groups [
    {:company, "Companies", "hero-building-office-2"},
    {:person, "People", "hero-users"},
    {:opportunity, "Opportunities", "hero-currency-dollar"},
    {:task, "Tasks", "hero-check-circle"}
  ]

  attr :state, :map, required: true

  @spec palette(map()) :: Phoenix.LiveView.Rendered.t()
  def palette(assigns) do
    assigns = assign(assigns, :groups, groups(assigns.state))

    ~H"""
    <div id="palette-hook" phx-hook="Palette">
      <dialog
        id="search-palette"
        phx-mounted={JS.ignore_attributes("open")}
        aria-label="Search workspace"
        class="mx-auto mt-[min(8dvh,72px)] w-[min(620px,calc(100%_-_32px))] overflow-hidden rounded-xl border border-line-strong bg-surface-3 text-[13px] text-fg shadow-xl backdrop:bg-black/30"
      >
        <div class="flex items-center gap-3 border-b border-line-faint px-4 py-2">
          <.icon name="hero-magnifying-glass" class="size-5 shrink-0 text-fg-secondary" />
          <input
            id="palette-term"
            phx-update="ignore"
            type="text"
            role="combobox"
            aria-controls="search-options"
            aria-expanded="false"
            aria-autocomplete="list"
            aria-label="Search records, actions and destinations"
            autocomplete="off"
            spellcheck="false"
            autofocus
            placeholder="Search workspace…"
            class="min-w-0 flex-1 bg-transparent py-3 text-base outline-none placeholder:text-fg-secondary"
          />
          <button
            type="button"
            id="search-close"
            aria-label="Close search"
            class="btn btn-ghost size-11 p-0"
          ><.icon name="hero-x-mark" class="size-5" /></button>
        </div>
        <div id="palette-results" data-revision={@state && @state.revision}>
          <div role="status" aria-live="polite">
            <p :if={@state && message(@state, @groups)} class="px-5 py-5 text-fg-secondary">
              {message(@state, @groups)}
            </p>
          </div>
          <div
            id="search-options"
            role="listbox"
            hidden={
              @state == nil or
                (@state.status != :unavailable and @state.forms == [] and @state.links == [] and
                   @groups == [])
            }
            aria-label="Workspace choices"
            class="max-h-[min(55dvh,calc(85dvh-10rem))] scroll-py-2 overflow-y-auto overscroll-contain px-2"
          >
            <button
              :if={@state && @state.status == :unavailable}
              id="palette-retry"
              type="button"
              tabindex="-1"
              role="option"
              aria-selected="false"
              phx-click="palette:retry"
              class="btn btn-ghost mb-2 w-full aria-selected:bg-surface-2"
            >Retry search</button>
            <div
              :for={{kind, title, icon, result} <- @groups}
              role="group"
              aria-label={title}
              class="py-2"
            >
              <div aria-hidden="true" class="px-3 py-1 text-xs font-medium text-fg-secondary">
                {title}
              </div>
              <.choice
                :if={result == :unavailable}
                id={"retry-#{kind}"}
                icon="hero-arrow-path"
                label={"Retry #{title}"}
                phx-value-retry={kind}
              />
              <.choice
                :for={{hit, index} <- Enum.with_index(hits(result))}
                id={"hit-#{kind}-#{index}"}
                icon={icon}
                label={hit.label}
                data-kind={kind}
                phx-value-kind={kind}
                phx-value-id={hit.id}
              />
            </div>
            <div :if={@state && @state.forms != []} role="group" aria-label="Create" class="py-2">
              <div aria-hidden="true" class="px-3 py-1 text-xs font-medium text-fg-secondary">
                Create
              </div>
              <.choice
                :for={item <- @state.forms}
                id={"create-#{item.key}"}
                label={item.label}
                icon="hero-plus"
                data-create={item.key}
                phx-value-create={item.key}
              />
            </div>
            <div :if={@state && @state.links != []} role="group" aria-label="Go to" class="py-2">
              <div aria-hidden="true" class="px-3 py-1 text-xs font-medium text-fg-secondary">
                Go to
              </div>
              <.choice
                :for={link <- @state.links}
                id={"go-#{link.key}"}
                label={link.label}
                icon={link.icon}
                phx-value-destination={link.key}
              />
            </div>
          </div>
        </div>
        <div class="flex flex-wrap gap-x-4 gap-y-1 border-t border-line-faint bg-surface-2 px-4 py-3 text-xs text-fg-secondary">
          <span>↑ ↓ Select</span><span>Enter Open</span><span class="ml-auto">Esc Close</span>
        </div>
      </dialog>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :rest, :global

  defp choice(assigns) do
    ~H"""
    <button
      id={"palette-#{@id}"}
      type="button"
      tabindex="-1"
      role="option"
      aria-selected="false"
      phx-click="palette:select"
      {@rest}
      class="group flex min-h-11 w-full items-center gap-3 rounded-lg px-3 py-2 text-left aria-selected:bg-surface-2 aria-selected:font-medium aria-selected:ring-1 aria-selected:ring-inset aria-selected:ring-line-soft"
    >
      <.icon name={@icon} class="size-4 shrink-0 text-fg-secondary" />
      <span class="min-w-0 flex-1 wrap-anywhere">{@label}</span>
      <.icon
        name="hero-arrow-turn-down-left"
        class="invisible size-4 shrink-0 text-fg-secondary group-aria-selected:visible"
      />
    </button>
    """
  end

  defp groups(%{status: :ready, search: %{groups: groups}}) do
    for {kind, title, icon} <- @groups,
        result = groups[kind],
        result not in [:empty, :denied],
        do: {kind, title, icon, result}
  end

  defp groups(_), do: []

  defp hits({:ok, hits}), do: hits
  defp hits(_), do: []

  defp message(%{status: :pending}, _), do: "Searching…"
  defp message(%{status: :expired}, _), do: "Session ended. Sign in again to search."
  defp message(%{status: :unavailable}, _), do: "Search is temporarily unavailable."
  defp message(%{notice: notice}, _) when is_binary(notice), do: notice
  defp message(%{links: [], forms: []}, []), do: "No matches"

  defp message(_, groups) do
    if Enum.any?(groups, &(elem(&1, 3) == :unavailable)), do: "Some results are unavailable."
  end
end
