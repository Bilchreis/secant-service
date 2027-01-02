defmodule SecantServiceWeb.ErrorJSON do
  @moduledoc "The bodies for errors on JSON requests."

  def render(template, _assigns) do
    %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
  end
end
