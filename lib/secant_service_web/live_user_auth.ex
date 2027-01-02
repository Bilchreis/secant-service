defmodule SecantServiceWeb.LiveUserAuth do
  @moduledoc """
  `on_mount` hooks for LiveViews that want a user (`:live_user_required`), none
  (`:live_no_user`) or either (`:live_user_optional`). A nested LiveView gets its
  user with `:current_user`.
  """

  import Phoenix.Component
  use SecantServiceWeb, :verified_routes

  alias AshAuthentication.Phoenix.LiveSession

  def on_mount(:current_user, _params, session, socket) do
    {:cont, LiveSession.assign_new_resources(socket, session)}
  end

  def on_mount(:live_user_optional, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:cont, socket}
    else
      {:cont, assign(socket, :current_user, nil)}
    end
  end

  def on_mount(:live_user_required, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:cont, socket}
    else
      # the router has no sign-in page yet, so no verified ~p route
      {:halt, Phoenix.LiveView.redirect(socket, to: "/sign-in")}
    end
  end

  def on_mount(:live_no_user, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}
    else
      {:cont, assign(socket, :current_user, nil)}
    end
  end
end
