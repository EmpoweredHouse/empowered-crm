defmodule CrmWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CrmWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="navbar px-4 sm:px-6 lg:px-8">
      <div class="flex-1">
        <a href="/" class="flex-1 flex w-fit items-center gap-2">
          <img src={~p"/images/logo.svg"} width="36" />
          <span class="text-sm font-semibold">v{Application.spec(:phoenix, :vsn)}</span>
        </a>
      </div>
      <div class="flex-none">
        <ul class="flex flex-column px-1 space-x-4 items-center">
          <li>
            <a href="https://phoenixframework.org/" class="btn btn-ghost">Website</a>
          </li>
          <li>
            <a href="https://github.com/phoenixframework/phoenix" class="btn btn-ghost">GitHub</a>
          </li>
          <li>
            <.theme_toggle />
          </li>
          <li>
            <a href="https://phoenix.hexdocs.pm/overview.html" class="btn btn-primary">
              Get Started <span aria-hidden="true">&rarr;</span>
            </a>
          </li>
        </ul>
      </div>
    </header>

    <main class="px-4 py-20 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-2xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The CRM's pages share the signed-in member's navigation and favorites.

  A list page gives a `title` (its icon and count as attributes), its `actions` beside the title,
  and a `toolbar` under it, each drawn as a band across the page; the page's content follows,
  inset. A page without a `title` has none of the bands. A record's page gives its title a
  `back` path and the `parent` it names, drawn as a breadcrumb, and is `flush`: its content (a
  `RecordComponents.record_page/1`) draws its own columns, edge to edge.

      <Layouts.crm flash={@flash} navigation={@navigation} favorites={@favorites}>
        <:title icon="hero-building-office-2" count={@count}>Companies</:title>
        <:actions><.button variant="primary">Add a company</.button></:actions>
        <:toolbar><.toolbar id="companies-toolbar" path={~p"/companies"} /></:toolbar>
        <.table id="companies" rows={@rows}>…</.table>
      </Layouts.crm>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :palette, :map, default: nil
  attr :navigation, :map, required: true, doc: "the member’s workspace links and permissions"
  attr :favorites, :list, default: [], doc: "the person's favorites, `%{path:, label:}`"

  slot :title, doc: "the page's title, in the band across its top" do
    attr :icon, :string, doc: "a `hero-*` icon before the title"
    attr :count, :integer, doc: "how many records the page lists"
    attr :back, :string, doc: "the list the record belongs to, as a breadcrumb before the title"
    attr :parent, :string, doc: "the name of that list"
  end

  slot :actions, doc: "the page's buttons, at the end of the title's band"
  slot :toolbar, doc: "the band under the title: search, filters, the trash"
  attr :flush, :boolean, default: false, doc: "the content draws its own insets"
  slot :inner_block, required: true

  def crm(assigns) do
    ~H"""
    <div class="crm-workspace flex min-h-dvh flex-col bg-canvas text-[13px] text-fg md:grid md:grid-cols-[240px_minmax(0,1fr)] md:grid-rows-[1fr_auto]">
      <button
        type="button"
        id="nav-open"
        aria-controls="crm-nav"
        aria-expanded="false"
        class="peer flex min-h-11 items-center gap-2 border-b border-line-faint bg-surface-1 px-4 text-sm font-medium md:hidden"
      >
        <.icon name="hero-bars-3" class="size-5" /> Workspace
      </button>
      <nav
        id="crm-nav"
        phx-hook=".WorkspaceDrawer"
        aria-label="Workspace"
        class="hidden shrink-0 flex-col gap-3 border-r border-line-faint bg-surface-1 px-2.5 py-3 peer-aria-expanded:flex max-md:fixed max-md:inset-y-0 max-md:left-0 max-md:z-50 max-md:w-72 max-md:max-w-full max-md:overflow-y-auto max-md:shadow-xl md:flex md:w-60 md:gap-3.5"
      >
        <div class="flex items-center justify-between">
          <button
            id="nav-close"
            type="button"
            aria-label="Close workspace navigation"
            class="order-last grid size-11 place-items-center rounded-md hover:bg-surface-2 md:hidden"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
          <.link
            id="home"
            href={~p"/"}
            class="flex h-11 items-center gap-2.5 rounded-md px-2 text-[14px] font-medium text-fg"
          >
            <svg class="size-[22px] shrink-0" viewBox="0 0 24 24" aria-hidden="true">
              <rect
                x="2.5"
                y="2.5"
                width="19"
                height="19"
                rx="5"
                fill="none"
                stroke="currentColor"
                stroke-width="1.6"
              />
              <rect x="9" y="9" width="6" height="6" class="fill-accent-ink" />
            </svg>
            CRM
          </.link>
        </div>

        <button
          type="button"
          id="workspace-search"
          aria-haspopup="dialog"
          aria-controls="search-palette"
          class="hidden h-8 items-center gap-2.5 rounded-md px-2 text-fg-secondary hover:bg-surface-2 hover:text-fg md:flex"
        >
          <.icon name="hero-magnifying-glass" class="size-4" /> Search
          <kbd aria-hidden="true" class="ml-auto font-mono text-[11px] text-fg-tertiary">⌘ K</kbd>
        </button>

        <div :if={@favorites != []} id="favorites" class="flex flex-col gap-0.5">
          <p class="px-2 pt-3 pb-1 text-[12px] font-medium text-fg-tertiary">
            Favorites
          </p>
          <div class="flex flex-col gap-0.5">
            <.link
              :for={favorite <- @favorites}
              navigate={favorite.path}
              class="flex min-h-11 md:min-h-8 shrink-0 items-center gap-2.5 rounded-md border border-transparent px-2 text-[13px] text-fg-secondary transition-colors hover:bg-surface-2 hover:text-fg max-w-full"
            >
              <span
                aria-hidden="true"
                class="grid size-4 shrink-0 place-items-center rounded border border-line-soft bg-surface-3 text-[9px] font-medium"
              >
                {CrmWeb.RecordComponents.first_letter(favorite.label)}
              </span>
              <span class="truncate">{favorite.label}</span>
            </.link>
          </div>
        </div>

        <ul
          :if={@navigation.links != []}
          aria-label="Workspace destinations"
          class="flex flex-1 flex-col gap-0.5"
        >
          <li aria-hidden="true" class="px-2 pt-3 pb-1 text-xs font-medium text-fg-tertiary">
            Workspace
          </li>
          <li
            :for={link <- @navigation.links}
            class={link.key == :settings && "mt-auto border-t border-line-faint pt-2.5"}
          >
            <.nav_link
              id={"nav-#{link.key}"}
              path={link.path}
              shortcut={link.shortcut}
              icon={link.icon}
              on={link.active?}
            >
              {link.label}
            </.nav_link>
          </li>
        </ul>
        <div class="mt-auto flex items-center justify-between gap-2 px-2 md:py-2">
          <.theme_toggle />
          <button type="submit" form="sign-out" class="btn btn-ghost btn-sm">Sign out</button>
        </div>
      </nav>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".WorkspaceDrawer">
        // A live redirect replaces the opener before the destination mounts.
        let focusOnMount = false

        export default {
          mounted() {
            const drawer = this.el
            const opener = document.getElementById("nav-open")
            const closer = drawer.querySelector("#nav-close")
            if (focusOnMount) {
              focusOnMount = false
              opener.focus()
            }
            const expanded = () => opener.getAttribute("aria-expanded") === "true"
            const close = () => {
              this.js().setAttribute(opener, "aria-expanded", "false")
              opener.focus()
            }

            this.events = new AbortController()
            const options = {signal: this.events.signal}
            opener.addEventListener("click", () => {
              if (expanded()) return close()
              this.js().setAttribute(opener, "aria-expanded", "true")
              closer.focus()
            }, options)
            closer.addEventListener("click", close, options)
            drawer.addEventListener("keydown", event => {
              if (expanded() && event.key === "Escape") {
                event.preventDefault()
                close()
              }
            }, options)
            document.addEventListener("pointerdown", event => {
              if (expanded() && !drawer.contains(event.target) && !opener.contains(event.target)) close()
            }, options)
            document.addEventListener("focusin", event => {
              if (expanded() && !drawer.contains(event.target)) {
                this.js().setAttribute(opener, "aria-expanded", "false")
              }
            }, options)
            window.matchMedia("(min-width: 48rem)").addEventListener("change", () => {
              this.js().setAttribute(opener, "aria-expanded", "false")
            }, options)
            window.addEventListener("phx:page-loading-start", event => {
              if (!expanded() || event.detail.kind !== "redirect") return
              focusOnMount = true
              close()
            }, options)
          },
          destroyed() {
            this.events.abort()
          }
        }
      </script>

      <div class="flex min-w-0 flex-1 flex-col">
        <main
          id="workspace-page"
          tabindex="-1"
          class="flex flex-1 flex-col [&_:focus]:scroll-mb-16 [&_table]:relative"
        >
          <header
            :for={title <- @title}
            id="page-header"
            class="flex flex-wrap items-center gap-3 border-b border-line-faint bg-surface-1 px-4 py-3 md:px-6 max-sm:has-[input[type=search]]:[&_.btn-accent]:ml-auto"
          >
            <.icon :if={title[:icon]} name={title.icon} class="size-4 shrink-0" />
            <nav :if={title[:back]} aria-label="Breadcrumb" class="flex min-w-0 items-center gap-2">
              <.link
                id="back"
                navigate={title.back}
                class="btn btn-ghost btn-sm h-9 font-medium text-fg-secondary"
              >
                {title[:parent]}
              </.link>
              <span aria-hidden="true" class="text-fg-tertiary">/</span>
              <h1 class="truncate text-[13px] font-medium" aria-current="page">
                {render_slot(title)}
              </h1>
            </nav>
            <h1 :if={!title[:back]} tabindex="-1" class="text-[16px] font-medium">
              {render_slot(title)}
            </h1>
            <span :if={title[:count]} id="page-count" class="tabular-nums text-fg-tertiary">
              {title.count}
            </span>
            <div class="ml-auto flex min-w-0 flex-wrap items-center gap-2 max-sm:has-[input[type=search]]:contents">
              {render_slot(@actions)}
            </div>
          </header>
          <div
            :if={@toolbar != []}
            class="border-b border-line-faint px-4 py-2.5 md:px-6 [&_.fieldset]:mb-0 [&_.fieldset]:py-0"
          >
            {render_slot(@toolbar)}
          </div>
          <div :if={!@flush} class="flex-1 space-y-5 p-4 md:p-6">
            {render_slot(@inner_block)}
          </div>
          <div :if={@flush} class="flex flex-1 flex-col">{render_slot(@inner_block)}</div>
        </main>
        <CrmWeb.PaletteComponents.palette state={@palette} />
      </div>
      <.keybar navigation={@navigation} title={@title} />
    </div>

    <.flash_group flash={@flash} />
    """
  end

  attr :navigation, :map, required: true
  attr :title, :list, required: true

  defp keybar(assigns) do
    ~H"""
    <footer
      id="keybar"
      phx-hook="ShortcutHelp"
      phx-update="ignore"
      data-targets={Jason.encode!(hint_targets(@title, @navigation))}
      class="sticky bottom-0 z-10 col-span-full flex min-h-12 shrink-0 items-center gap-x-3 md:flex-wrap gap-y-1 border-t border-line-soft bg-surface-1 px-3 text-xs text-fg-secondary md:min-h-9 md:gap-x-4 md:px-4 md:py-1"
    >
      <span class="hidden items-center gap-2 lg:flex">
        <.key>Tab</.key>
        Move focus
      </span>
      <.action_hint />
      <span data-go-hint hidden class="space-x-1 max-sm:hidden">
        <.key>G</.key><span>Go to…</span>
      </span>
      <span data-go-pending hidden role="status" class="space-x-1"><.key>G</.key><span>then…</span></span>
      <button
        id="search-open"
        type="button"
        aria-haspopup="dialog"
        aria-controls="search-palette"
        aria-keyshortcuts="Control+k Meta+k"
        class="ml-auto flex min-h-11 shrink-0 items-center gap-1.5 rounded-md px-2 font-medium md:min-h-7 md:px-1.5 hover:bg-surface-2 hover:text-fg"
      >
        <.icon name="hero-magnifying-glass" class="size-4" /> Search
        <span data-search-hint hidden class="max-sm:hidden"><.key>/</.key></span>
      </button>
      <button
        type="button"
        id="help-open"
        aria-haspopup="dialog"
        aria-controls="shortcut-help"
        aria-keyshortcuts="?"
        class="flex min-h-11 shrink-0 items-center gap-2 rounded-md px-2 font-medium md:min-h-7 md:px-1.5 hover:bg-surface-2 hover:text-fg"
      >
        <span data-help-key><.key>?</.key></span> Help
      </button>
      <dialog
        id="shortcut-help"
        aria-labelledby="help-title"
        class="mx-auto mt-[min(7dvh,56px)] max-h-[86dvh] w-[min(760px,calc(100%_-_32px))] overflow-y-auto rounded-xl border border-line-strong bg-surface-3 text-[13px] text-fg shadow-xl backdrop:bg-black/30"
      >
        <div class="flex items-center gap-2.5 border-b border-line-faint py-3.5 pr-4 pl-6">
          <h2 id="help-title" class="flex-1 text-base font-medium">Keyboard shortcuts</h2>
          <.key>Esc</.key>
          <button
            type="button"
            id="help-close"
            autofocus
            aria-label="Close"
            class="btn btn-ghost btn-square size-9"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div class="flex flex-wrap gap-x-10 gap-y-6 px-6 pt-5 pb-6">
          <section class="min-w-0 flex-[1_1_280px]">
            <p class="mt-2 text-fg-secondary">
              After closing help, use Tab to move focus and Enter to activate a link or button.
            </p>
            <label class="mt-3 flex min-h-11 cursor-pointer items-center gap-3 font-medium">
              <input type="checkbox" id="character-shortcuts" class="checkbox checkbox-sm" checked />
              Enable character shortcuts in this browser
            </label>
            <ul class="mt-2 divide-y divide-line-faint">
              <li class="flex items-center justify-between py-3">
                Move forward
                <.key>Tab</.key>
              </li>
              <li class="flex items-center justify-between py-3">
                Move back
                <.key>Shift + Tab</.key>
              </li>
              <li class="has-[[hidden]]:hidden"><.action_hint expanded /></li>
              <li data-character-help class="items-center justify-between py-3 [&:not([hidden])]:flex">
                Open help outside fields
                <.key>?</.key>
              </li>
              <li class="flex items-center justify-between py-3">
                Close help
                <.key>Esc</.key>
              </li>
              <li class="flex items-center justify-between gap-2 py-3">
                Search outside fields
                <.key>Ctrl / ⌘ K</.key>
              </li>
              <li
                data-search-hint
                hidden
                class="items-center justify-between py-3 [&:not([hidden])]:flex"
              >
                Search
                <.key>/</.key>
              </li>
            </ul>
          </section>
          <section data-destinations hidden class="min-w-0 flex-[1_1_240px]">
            <h3 class="font-semibold">Go to</h3>
            <p class="mt-1 text-fg-secondary">Outside fields and dialogs, press G then a letter.</p>
            <ul class="mt-3 divide-y divide-line-faint [&>li]:min-h-9"></ul>
            <template>
              <li class="flex items-center justify-between gap-2">
                <span></span>
                <.key>{""}</.key>
              </li>
            </template>
          </section>
        </div>
      </dialog>
    </footer>
    """
  end

  attr :expanded, :boolean, default: false

  defp action_hint(assigns) do
    ~H"""
    <span
      hidden
      class={[
        "min-w-0 items-center gap-2 [&:not([hidden])]:flex",
        @expanded && "flex-row-reverse justify-between py-3"
      ]}
    >
      <.key>Enter</.key>
      <span data-action class="min-w-0"></span>
    </span>
    """
  end

  slot :inner_block, required: true

  defp key(assigns) do
    ~H"""
    <kbd class="h-5 min-w-5 shrink-0 rounded border border-line-strong bg-surface-3 px-1 text-center font-mono text-[11px] leading-[18px] text-fg-tertiary">
      {render_slot(@inner_block)}
    </kbd>
    """
  end

  # Only offer the breadcrumb when the member can also read the parent list.
  defp hint_targets([%{back: path}], navigation) do
    back = if Enum.any?(navigation.links, &(&1.path == path)), do: ["#back"], else: []

    [
      "form[phx-submit=save] button[id$=-form-submit]",
      "#page-header button[phx-click=edit]",
      "#favorite" | back
    ]
  end

  defp hint_targets([], navigation) do
    if Enum.any?(navigation.links, & &1.active?),
      do: ["#block-submit"],
      else: []
  end

  defp hint_targets(_title, navigation) do
    create =
      if navigation.can_create?,
        do: [
          "form[phx-submit=add] button[id$=-form-submit]",
          "#page-header button[phx-click=toggle_add]",
          "#page-header button[phx-click=add]",
          "#campaign-add",
          "#workflow-add"
        ],
        else: []

    views = if Enum.any?(navigation.links, & &1.active?), do: ["#to-table", "#to-board"], else: []
    ["#preview-open", "#preview-close"] ++ create ++ views
  end

  attr :id, :string, required: true
  attr :path, :string, required: true
  attr :shortcut, :string, required: true
  attr :icon, :string, required: true
  attr :on, :boolean, default: false
  slot :inner_block, required: true

  defp nav_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@path}
      data-go-to={@shortcut}
      aria-current={if(@on, do: "page")}
      class={[
        "flex min-h-11 md:min-h-8 items-center gap-2.5 whitespace-nowrap rounded-md border px-2 text-[13px] transition-colors",
        if(@on,
          do: "border-line-soft bg-surface-3 font-medium text-fg",
          else: "border-transparent text-fg-secondary hover:bg-surface-2 hover:text-fg"
        )
      ]}
    >
      <.icon name={@icon} class="size-4 shrink-0" />
      <span data-destination>{render_slot(@inner_block)}</span>
      <kbd :if={@shortcut} aria-hidden="true" class="ml-auto font-mono text-[11px] text-fg-tertiary">
        G {String.upcase(@shortcut)}
      </kbd>
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        aria-label="Use system theme"
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        aria-label="Use light theme"
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        aria-label="Use dark theme"
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
