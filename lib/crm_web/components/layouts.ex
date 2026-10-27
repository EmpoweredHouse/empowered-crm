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
  The CRM's pages: the objects down the side, the page beside them. `current` names the
  object whose pages are open, and marks it.

      <Layouts.crm flash={@flash} current={:companies}>
        <h1>Companies</h1>
      </Layouts.crm>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current, :atom, default: nil, doc: "the object whose pages are open"
  attr :favorites, :list, default: [], doc: "the person's favorites, `%{path:, label:}`"
  slot :inner_block, required: true

  def crm(assigns) do
    assigns =
      assign(assigns, :sections, [
        {:companies, "Companies", ~p"/companies", "hero-building-office-2"},
        {:people, "People", ~p"/people", "hero-user"},
        {:opportunities, "Opportunities", ~p"/opportunities", "hero-currency-dollar"},
        {:notes, "Notes", ~p"/notes", "hero-document-text"},
        {:tasks, "Tasks", ~p"/tasks", "hero-check-circle"},
        {:dashboards, "Dashboards", ~p"/dashboards", "hero-chart-bar"},
        {:campaigns, "Campaigns", ~p"/campaigns", "hero-envelope"},
        {:workflows, "Workflows", ~p"/workflows", "hero-bolt"}
      ])

    ~H"""
    <div class="flex min-h-[calc(100vh-3rem)]">
      <nav
        id="crm-nav"
        aria-label="Objects"
        class="w-56 shrink-0 border-r border-line-faint bg-surface-1 px-3 py-6"
      >
        <a href="/" class="mb-6 block px-3 eh-h3">Crm</a>
        <ul class="space-y-1">
          <li :for={{key, label, path, icon} <- @sections}>
            <.link
              id={"nav-#{key}"}
              navigate={path}
              aria-current={if(@current == key, do: "page")}
              class={[
                "flex items-center gap-2 rounded px-3 py-2 eh-body transition-colors",
                if(@current == key,
                  do: "bg-surface-2 text-fg",
                  else: "text-fg-secondary hover:bg-surface-2 hover:text-fg"
                )
              ]}
            >
              <.icon name={icon} class="size-4" />
              {label}
            </.link>
          </li>
        </ul>
        <div :if={@favorites != []} id="favorites" class="mt-6 space-y-1">
          <p class="px-3 eh-eyebrow">Favorites</p>
          <.link
            :for={favorite <- @favorites}
            navigate={favorite.path}
            class="flex items-center gap-2 truncate rounded px-3 py-1 eh-body text-fg-secondary hover:bg-surface-2 hover:text-fg"
          >
            <.icon name="hero-star-micro" class="size-3" />
            {favorite.label}
          </.link>
        </div>
        <.link
          id="nav-settings"
          navigate={~p"/settings/accounts"}
          class={[
            "mt-6 flex items-center gap-2 rounded px-3 py-2 eh-body",
            if(@current == :settings,
              do: "bg-surface-2 text-fg",
              else: "text-fg-secondary hover:bg-surface-2 hover:text-fg"
            )
          ]}
        >
          <.icon name="hero-cog-6-tooth" class="size-4" /> Settings
        </.link>
        <div class="mt-8 px-3">
          <.theme_toggle />
        </div>
      </nav>

      <main class="min-w-0 flex-1 px-6 py-8 lg:px-10">
        <div class="mx-auto max-w-6xl space-y-6">
          {render_slot(@inner_block)}
        </div>
      </main>
    </div>

    <.flash_group flash={@flash} />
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
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
