defmodule SecantServiceWeb.SystemViewComponents.OfflineMark do
  @moduledoc """
  The mark on the frame of a plot whose node is disconnected. The line itself
  is recorded data and stays as it is.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents, only: [icon: 1]

  attr :title, :string, required: true
  attr :class, :any, default: nil

  def offline_mark(assigns) do
    ~H"""
    <span
      data-offline
      title={@title}
      class={["inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-[11px]", @class]}
    >
      <.icon name="hero-signal-slash-micro" class="sv-offline-icon size-3" /> disconnected
    </span>
    """
  end
end
