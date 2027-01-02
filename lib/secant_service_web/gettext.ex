defmodule SecantServiceWeb.Gettext do
  @moduledoc "The Gettext backend of the web interface."
  use Gettext.Backend, otp_app: :secant_service
end
