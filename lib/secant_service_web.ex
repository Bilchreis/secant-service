defmodule SecantServiceWeb do
  @moduledoc """
  `use SecantServiceWeb, :controller` (or `:html`, `:live_view`, ...) brings the
  imports, uses and aliases of that kind of module.

  The quoted expressions run in every such module, so they define no functions.
  """

  def static_paths, do: ~w(assets fonts images robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller,
        formats: [:html, :json],
        layouts: [html: SecantServiceWeb.Layouts]

      import Plug.Conn
      import SecantServiceWeb.Gettext

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      use Gettext, backend: SecantServiceWeb.Gettext

      import Phoenix.HTML
      import SecantServiceWeb.CoreComponents
      import SecantServiceWeb.Components.LocalTime

      alias Phoenix.LiveView.JS
      alias SecantServiceWeb.Layouts

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: SecantServiceWeb.Endpoint,
        router: SecantServiceWeb.Router,
        statics: SecantServiceWeb.static_paths()
    end
  end

  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
