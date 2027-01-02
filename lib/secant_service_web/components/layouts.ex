defmodule SecantServiceWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SecantServiceWeb, :html

  embed_templates "layouts/*"

  # The dev server gets an orange favicon, so its tabs stand apart from
  # deployed instances (blue).
  @favicon if Application.compile_env(:secant_service, :dev_routes),
             do: "favicon-dev.svg",
             else: "favicon.svg"

  defp favicon, do: @favicon

  @doc """
  Renders the secant mark: a disc cut by a secant line.

  Its colours are those of `priv/static/images/logo.svg`, whatever the theme's
  are. It is inline SVG rather than an `<img>` so that they follow the app's
  theme toggle and what the mark stands on; the file can only follow the OS.
  """
  attr :class, :any, default: nil
  attr :rest, :global

  def logo(assigns) do
    ~H"""
    <svg viewBox="0 0 100 100" class={@class} aria-hidden="true" {@rest}>
      <g transform="rotate(-30 50 50)">
        <path fill="var(--sc-logo-light)" d="M15.77 33.5A38 38 0 0 1 84.23 33.5Z" />
        <path fill="var(--sc-logo-deep)" d="M87.25 42.5A38 38 0 1 1 12.75 42.5Z" />
        <path stroke="var(--sc-logo-line)" stroke-width="4" stroke-linecap="round" d="M5 38H95" />
      </g>
    </svg>
    """
  end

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
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :active, :atom,
    default: nil,
    doc: "highlights a nav entry (:dashboard, :browse or :systems)"

  attr :title, :string,
    default: nil,
    doc: "the page's heading; nil for a page with one of its own"

  slot :subtitle, doc: "says below the title what the page is for"
  slot :inner_block, required: true
  slot :actions, doc: "buttons at the right of `title`"
  slot :notices, doc: "messages of the page's own, above those of the flash"

  def app(assigns) do
    ~H"""
    <%!-- its height while it is a bar above the page (on phones), as --app-bar-h
          on the document, places what a page keeps in view below it --%>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".AppBarHeight">
      export default {
        mounted() {
          const root = document.documentElement;
          const beside = window.matchMedia("(min-width: 48rem)");
          // not once the page is left: it is out of the document before destroyed()
          this.measure = () => {
            if (this.el.isConnected)
              root.style.setProperty("--app-bar-h", (beside.matches ? 0 : this.el.offsetHeight) + "px");
          };
          this.measure();
          this.observer = new ResizeObserver(this.measure);
          this.observer.observe(this.el);
        },
        destroyed() {
          this.observer.disconnect();
        }
      }
    </script>
    <div class="sc-shell">
      <header id="app-top-bar" phx-hook=".AppBarHeight" class="sc-spine">
        <.link
          navigate={~p"/"}
          id="home-link"
          title="secant: start page"
          class="flex flex-col items-center gap-1 rounded-lg px-1.5 py-1 md:mb-3"
        >
          <.logo class="size-7 md:size-11" />
          <span class="text-sm font-bold tracking-wide max-md:sr-only">secant</span>
          <span id="app-version" class="text-[11px] leading-none text-spine-muted">
            v{Application.spec(:secant_service, :vsn)}
          </span>
        </.link>
        <nav class="flex gap-1 max-md:flex-1 md:w-full md:flex-col" aria-label="Main">
          <.spine_link
            id="nav-dashboard"
            to={~p"/dashboard"}
            icon={["hero-signal", "hero-signal-solid"]}
            current={@active == :dashboard}
          >
            Live
          </.spine_link>
          <.spine_link
            id="nav-systems"
            to={~p"/systems"}
            icon={["hero-squares-2x2", "hero-squares-2x2-solid"]}
            current={@active == :systems}
          >
            Systems
          </.spine_link>
          <.spine_link
            id="nav-browse"
            to={~p"/browse"}
            icon={["hero-chart-bar", "hero-chart-bar-solid"]}
            current={@active == :browse}
          >
            Recordings
          </.spine_link>
        </nav>
        <div class="flex items-center gap-1 md:mt-auto md:w-full md:flex-col">
          <.advanced_switch />
          <.theme_toggle />
        </div>
      </header>

      <div class="sc-stage">
        <main class="p-3 md:p-4">
          <div :if={@title} class="mb-4 flex flex-wrap items-end justify-between gap-x-6 gap-y-3">
            <div class="min-w-0">
              <h1 class="sc-title">{@title}</h1>
              <p :if={@subtitle != []} class="mt-1.5 max-w-3xl text-[15px] text-muted text-pretty">
                {render_slot(@subtitle)}
              </p>
            </div>
            <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
              {render_slot(@actions)}
            </div>
          </div>
          {render_slot(@inner_block)}
        </main>
      </div>
    </div>

    <.flash_group flash={@flash}>{render_slot(@notices)}</.flash_group>
    """
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :icon, :list, required: true, doc: "its name in outline, and filled for the current page"
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp spine_link(assigns) do
    ~H"""
    <.link id={@id} navigate={@to} aria-current={@current && "page"} class="sc-spine-link">
      <.icon name={Enum.at(@icon, if(@current, do: 1, else: 0))} class="size-5 md:size-6" />
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  The switch for what only developers and sample environment staff need. It is
  kept per browser and works in CSS alone: `sc-adv` marks what it shows,
  `sc-plain` what is there instead without it.
  """
  def advanced_switch(assigns) do
    ~H"""
    <button
      id="advanced-switch"
      type="button"
      role="switch"
      aria-checked="false"
      phx-hook="ViewChoice"
      phx-update="ignore"
      data-choice="advanced"
      title="Show technical details: addresses, classes, data types, and what a node marks as advanced"
      class="sc-spine-link group"
    >
      <span class="relative h-4 w-7 rounded-full bg-white/20 transition-colors group-aria-checked:bg-accent md:h-[1.125rem] md:w-8">
        <span class="absolute top-0.5 left-0.5 size-3 rounded-full bg-white transition-[left] group-aria-checked:left-3.5 md:size-3.5 md:group-aria-checked:left-4"></span>
      </span>
      Advanced
    </button>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"
  slot :inner_block, doc: "other messages, above those of the flash"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      aria-live="polite"
      class="pointer-events-none fixed top-[calc(var(--app-bar-h,3.25rem)+0.5rem)] right-3 z-50 flex w-80 flex-col gap-2 sm:w-96"
    >
      {render_slot(@inner_block)}
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("Connection to server lost")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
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
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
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

  It stands on the spine, which is dark in both.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="flex items-center" role="group" aria-label="Colour theme">
      <button
        type="button"
        class="flex cursor-pointer items-center justify-center rounded-md p-1.5 text-spine-muted transition-colors hover:text-white [html:not([data-theme])_&]:bg-white/15 [html:not([data-theme])_&]:text-white"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        aria-label="System theme"
        title="System theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="flex cursor-pointer items-center justify-center rounded-md p-1.5 text-spine-muted transition-colors hover:text-white [[data-theme=light]_&]:bg-white/15 [[data-theme=light]_&]:text-white"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label="Light theme"
        title="Light theme"
      >
        <.icon name="hero-sun-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="flex cursor-pointer items-center justify-center rounded-md p-1.5 text-spine-muted transition-colors hover:text-white [[data-theme=dark]_&]:bg-white/15 [[data-theme=dark]_&]:text-white"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label="Dark theme"
        title="Dark theme"
      >
        <.icon name="hero-moon-micro" class="size-4" />
      </button>
    </div>
    """
  end
end
