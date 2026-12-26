defmodule SecantServiceWeb.SystemViewComponents.OfflineMark do
  @moduledoc """
  The mark on the frame of a plot whose node is disconnected or, in a
  historical view, was not recorded at the time shown. The line itself is
  recorded data and stays as it is.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents, only: [icon: 1]

  attr :offline, :any, required: true, doc: "`{:live | :historical, tooltip}`"
  attr :class, :any, default: nil

  def offline_mark(%{offline: {mode, title}} = assigns) do
    assigns =
      assign(assigns,
        title: title,
        label: if(mode == :historical, do: "not recorded", else: "disconnected")
      )

    ~H"""
    <span
      data-offline
      title={@title}
      class={["inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-[11px]", @class]}
    >
      <.icon name="hero-signal-slash-micro" class="sv-offline-icon size-3" /> {@label}
    </span>
    """
  end
end
