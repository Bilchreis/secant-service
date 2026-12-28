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
      class="sc-top sticky top-0 z-30"
    >
      <div class="mx-auto flex max-w-[2560px] flex-wrap items-center gap-x-5 gap-y-2 px-4 py-2.5">
        <.link href={~p"/"} class="sc-brand flex items-center gap-2" id="home-link">
          <.logo class="size-9" /> secant
        </.link>
        <nav class="sc-nav flex items-center gap-1" aria-label="Main">
          <.link
            :for={
              {section, title, icon, path} <- [
                {:dashboard, "Dashboard", "hero-chart-bar-square", ~p"/dashboard"},
                {:systems, "Systems", "hero-squares-2x2", ~p"/systems"},
                {:browse, "Recordings", "hero-clock", ~p"/browse"}
              ]
            }
            id={"nav-#{section}"}
            navigate={path}
            aria-current={@active == section && "page"}
          >
            <.icon name={icon} class="size-[18px]" /> {title}
          </.link>
        </nav>
        <div class="sc-tools ml-auto flex flex-wrap items-center gap-2">
          <div :if={@actions != []} class="sc-actions flex items-center gap-2">
            {render_slot(@actions)}
          </div>
          <div id="appearance-controls" class="contents" phx-update="ignore">
            <button
              id="advanced-toggle"
              type="button"
              role="switch"
              aria-checked="false"
              title="Show technical details, including identifiers, timestamps and configuration"
            >
              Advanced <span aria-hidden="true"></span>
            </button>
            <.theme_toggle />
          </div>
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
    <div class="sc-themes flex" role="group" aria-label="Colour theme">
      <button
        :for={
          {name, icon} <- [
            {"system", "hero-computer-desktop-micro"},
            {"light", "hero-sun-micro"},
            {"dark", "hero-moon-micro"}
          ]
        }
        type="button"
        data-phx-theme={name}
        aria-label={String.capitalize(name) <> " theme"}
        title={String.capitalize(name) <> " theme"}
      >
        <.icon name={icon} class="size-4" />
      </button>
    </div>
    """
  end
end
