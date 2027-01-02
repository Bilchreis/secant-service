defmodule SecantServiceWeb.ErrorHTML do
  @moduledoc "The pages for errors on HTML requests."
  use SecantServiceWeb, :html

  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
