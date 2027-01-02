defmodule SecantService.Accounts.User.Senders.SendPasswordResetEmail do
  @moduledoc "Sends the email with which a user resets their password."

  use AshAuthentication.Sender
  use SecantServiceWeb, :verified_routes

  import Swoosh.Email

  alias SecantService.Mailer

  @impl true
  def send(user, token, _) do
    new()
    # a placeholder until a mailer is configured
    |> from({"noreply", "noreply@example.com"})
    |> to(to_string(user.email))
    |> subject("Reset your password")
    |> html_body(body(token: token))
    |> Mailer.deliver!()
  end

  defp body(params) do
    # this page isn't in the router yet, so it can't be a verified route
    url = SecantServiceWeb.Endpoint.url() <> "/password-reset/#{params[:token]}"

    """
    <p>Click this link to reset your password:</p>
    <p><a href="#{url}">#{url}</a></p>
    """
  end
end
