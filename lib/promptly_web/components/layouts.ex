defmodule PromptlyWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use PromptlyWeb, :html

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

  attr :active, :atom,
    default: nil,
    values: [nil, :episodes, :new, :shows, :library, :pronunciations, :settings],
    doc: "the nav item to highlight"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :nav_items, nav_items())

    ~H"""
    <div class="flex min-h-screen flex-col">
      <header class="sticky top-0 z-30 border-b border-base-300 bg-base-100/80 backdrop-blur">
        <div class="mx-auto flex max-w-6xl items-center gap-3 px-4 py-3 sm:px-6 lg:px-8">
          <.link navigate={~p"/"} id="brand" class="flex items-center gap-2">
            <span class="grid size-9 place-items-center rounded-xl bg-primary text-primary-content">
              <.icon name="hero-microphone-solid" class="size-5" />
            </span>
            <span class="leading-tight">
              <span class="block text-lg font-bold tracking-tight">Promptly</span>
              <span class="hidden text-xs opacity-60 sm:block">
                A podcast about anything, on demand.
              </span>
            </span>
          </.link>

          <nav id="main-nav" aria-label="Main" class="ml-auto hidden items-center gap-1 lg:flex">
            <.link
              :for={item <- @nav_items}
              id={"nav-#{item.key}"}
              navigate={item.path}
              aria-current={if @active == item.key, do: "page"}
              class={[
                "rounded-lg px-3 py-2 text-sm font-medium transition-colors hover:bg-base-200",
                @active == item.key && "bg-primary/15 text-primary"
              ]}
            >
              {item.label}
            </.link>
          </nav>

          <div class="ml-auto lg:ml-3">
            <.theme_toggle />
          </div>
        </div>

        <nav
          id="mobile-nav"
          aria-label="Main (mobile)"
          class="flex gap-1 overflow-x-auto border-t border-base-300 px-3 py-2 lg:hidden"
        >
          <.link
            :for={item <- @nav_items}
            id={"mobile-nav-#{item.key}"}
            navigate={item.path}
            aria-current={if @active == item.key, do: "page"}
            class={[
              "shrink-0 rounded-lg px-3 py-1.5 text-sm font-medium hover:bg-base-200",
              @active == item.key && "bg-primary/15 text-primary"
            ]}
          >
            {item.label}
          </.link>
        </nav>
      </header>

      <main class="mx-auto w-full max-w-6xl flex-1 px-4 py-8 sm:px-6 lg:px-8">
        <div class="space-y-6">
          {render_slot(@inner_block)}
        </div>
      </main>

      <footer
        id="footer"
        class="border-t border-base-300 px-4 py-6 text-center text-sm opacity-70 sm:px-6"
      >
        Promptly · A podcast about anything, on demand. ·
        <a
          id="source-link"
          href="https://github.com/calonmerc/Promptly"
          target="_blank"
          rel="noopener noreferrer"
          class="link link-hover font-medium"
        >
          Source on GitHub
        </a>
      </footer>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  defp nav_items do
    [
      %{key: :episodes, label: "Episodes", path: "/"},
      %{key: :new, label: "New episode", path: "/episodes/new"},
      %{key: :shows, label: "Shows", path: "/shows"},
      %{key: :library, label: "Library", path: "/library"},
      %{key: :pronunciations, label: "Pronunciations", path: "/pronunciations"},
      %{key: :settings, label: "Settings", path: "/settings"}
    ]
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
        title="We can't find the internet"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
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
