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

  It is inline SVG rather than an `<img>` so its colours follow the app's
  theme toggle; `priv/static/images/logo.svg` can only follow the OS setting.
  """
  attr :class, :any, default: nil
  attr :rest, :global

  def logo(assigns) do
    ~H"""
    <svg viewBox="0 0 100 100" class={@class} aria-hidden="true" {@rest}>
      <g transform="rotate(-30 50 50)">
        <path class="fill-accent" d="M15.77 33.5A38 38 0 0 1 84.23 33.5Z" />
        <path class="fill-primary" d="M87.25 42.5A38 38 0 1 1 12.75 42.5Z" />
        <path class="stroke-current" stroke-width="4" stroke-linecap="round" d="M5 38H95" />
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

  slot :inner_block, required: true
  slot :actions, doc: "extra buttons shown on the right of the top bar"

  def app(assigns) do
    ~H"""
    <%!-- its height, as --app-bar-h on the document, places what a page
          keeps in view below it (`top-[var(--app-bar-h)]`) --%>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".AppBarHeight">
      export default {
        mounted() {
          const root = document.documentElement;
          // not once the page is left: it is out of the document before destroyed()
          this.measure = () => {
            if (this.el.isConnected)
              root.style.setProperty("--app-bar-h", this.el.offsetHeight + "px");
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
    <header
      id="app-top-bar"
      phx-hook=".AppBarHeight"
      class="sticky top-0 z-30 border-b border-line bg-base-100/95 shadow-[var(--sc-shadow-card)] backdrop-blur-md"
    >
      <div class="mx-auto flex max-w-[2560px] flex-wrap items-center gap-x-5 gap-y-2 px-4 py-2">
        <.link
          navigate={~p"/"}
          class="group flex items-center gap-2.5 rounded-field pr-1 transition-opacity hover:opacity-90"
          id="home-link"
        >
          <span class="flex size-7 items-center justify-center rounded-field border border-line bg-base-200/80 shadow-[var(--sc-inset-well)]">
            <.logo class="size-5 transition-transform duration-300 group-hover:rotate-[-8deg]" />
          </span>
          <span class="flex items-baseline gap-2">
            <span class="text-[15px] font-bold tracking-tight text-base-content">secant</span>
            <span class="sc-dev-inline rounded border border-line bg-base-200 px-1.5 py-px font-mono text-[10px] font-medium text-muted">
              v{Application.spec(:secant_service, :vsn)}
            </span>
          </span>
        </.link>

        <nav
          class="flex items-center gap-1 rounded-field border border-line bg-base-200/80 p-0.5 shadow-[var(--sc-inset-well)]"
          aria-label="Main"
        >
          <.link
            id="nav-dashboard"
            navigate={~p"/dashboard"}
            aria-current={@active == :dashboard && "page"}
            class={[
              "inline-flex items-center gap-1.5 rounded-[5px] px-3 py-1 text-[13px] font-medium transition-all",
              if(@active == :dashboard,
                do: "bg-base-100 text-base-content shadow-[var(--sc-shadow-card)] font-semibold",
                else: "text-muted hover:text-base-content hover:bg-base-100/60"
              )
            ]}
          >
            <.icon
              name="hero-signal-micro"
              class={["size-3.5", if(@active == :dashboard, do: "text-primary", else: "opacity-70")]}
            /> Dashboard
          </.link>
          <.link
            id="nav-systems"
            navigate={~p"/systems"}
            aria-current={@active == :systems && "page"}
            class={[
              "inline-flex items-center gap-1.5 rounded-[5px] px-3 py-1 text-[13px] font-medium transition-all",
              if(@active == :systems,
                do: "bg-base-100 text-base-content shadow-[var(--sc-shadow-card)] font-semibold",
                else: "text-muted hover:text-base-content hover:bg-base-100/60"
              )
            ]}
          >
            <.icon
              name="hero-squares-2x2-micro"
              class={["size-3.5", if(@active == :systems, do: "text-primary", else: "opacity-70")]}
            /> Systems
          </.link>
          <.link
            id="nav-browse"
            navigate={~p"/browse"}
            aria-current={@active == :browse && "page"}
            class={[
              "inline-flex items-center gap-1.5 rounded-[5px] px-3 py-1 text-[13px] font-medium transition-all",
              if(@active == :browse,
                do: "bg-base-100 text-base-content shadow-[var(--sc-shadow-card)] font-semibold",
                else: "text-muted hover:text-base-content hover:bg-base-100/60"
              )
            ]}
          >
            <.icon
              name="hero-clock-micro"
              class={["size-3.5", if(@active == :browse, do: "text-primary", else: "opacity-70")]}
            /> Recordings
          </.link>
        </nav>

        <div class="flex-1"></div>

        <div class="flex items-center gap-2">
          {render_slot(@actions)}
          <span
            :if={@actions != []}
            aria-hidden="true"
            class="mx-0.5 hidden h-5 w-px bg-line sm:inline-block"
          ></span>
          <.advanced_toggle />
          <.theme_toggle />
        </div>
      </div>
    </header>

    <main class="mx-auto max-w-[2560px] px-4 py-4">
      {render_slot(@inner_block)}
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Toggles Advanced (developer / sample-environment) mode on `<html>` via
  `data-dev`, persisted in `localStorage`.
  """
  def advanced_toggle(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".AdvancedToggle">
      export default {
        mounted() {
          this.sync = () => {
            const on = document.documentElement.hasAttribute("data-dev");
            this.el.setAttribute("aria-pressed", String(on));
          };
          this.sync();
          window.addEventListener("secant:dev-change", this.sync);
        },
        updated() {
          this.sync();
        },
        destroyed() {
          window.removeEventListener("secant:dev-change", this.sync);
        }
      }
    </script>
    <button
      type="button"
      id="advanced-mode-toggle"
      phx-hook=".AdvancedToggle"
      phx-click={JS.dispatch("phx:toggle-dev")}
      aria-pressed="false"
      title="Advanced mode: show or hide technical SECoP details (addresses, UUIDs, schemas, calibration, diagnostic parameters, and reading timestamps)"
      class="inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-field border border-line bg-base-200/80 px-2.5 text-xs font-medium text-muted shadow-[var(--sc-inset-well)] transition-all hover:border-[var(--sc-line-strong)] hover:text-base-content"
    >
      <span class="sc-adv-dot size-1.5 rounded-full bg-muted/45 transition-colors"></span>
      <.icon name="hero-adjustments-horizontal-micro" class="size-3.5" />
      <span class="hidden sm:inline">Advanced</span>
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

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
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

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div
      class="relative flex h-8 flex-row items-center rounded-field border border-line bg-base-200/80 p-0.5 shadow-[var(--sc-inset-well)]"
      role="group"
      aria-label="Colour theme"
    >
      <div class="absolute top-0.5 left-0.5 h-[calc(100%-0.25rem)] w-[calc((100%-0.25rem)/3)] rounded-[5px] bg-base-100 shadow-[var(--sc-shadow-card)] transition-[left] duration-200 [[data-theme=light]_&]:left-[calc(0.125rem+(100%-0.25rem)/3)] [[data-theme=dark]_&]:left-[calc(0.125rem+2*(100%-0.25rem)/3)]" />

      <button
        type="button"
        class="relative flex h-full w-7 cursor-pointer items-center justify-center text-muted transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        aria-label="System theme"
        title="System theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-3.5" />
      </button>

      <button
        type="button"
        class="relative flex h-full w-7 cursor-pointer items-center justify-center text-muted transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label="Light theme"
        title="Light theme"
      >
        <.icon name="hero-sun-micro" class="size-3.5" />
      </button>

      <button
        type="button"
        class="relative flex h-full w-7 cursor-pointer items-center justify-center text-muted transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label="Dark theme"
        title="Dark theme"
      >
        <.icon name="hero-moon-micro" class="size-3.5" />
      </button>
    </div>
    """
  end
end
