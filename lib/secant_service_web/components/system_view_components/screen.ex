defmodule SecantServiceWeb.SystemViewComponents.Screen do
  @moduledoc """
  How a system view uses the screen: the buttons for the scale of its drawings
  and for fullscreen, for the headers of the live and the historical view.

  What was chosen is kept by the browser, on `<html>`
  (`assets/js/system_page.js`), and CSS does the rest (`.sv-page` in
  `app.css`): the server does not know the window.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents

  @doc """
  Fit / 100 % and fullscreen. CSS shows the first only when the view has a
  drawing that takes part in fitting (`sv-fit`), and the second only where the
  browser allows it.
  """
  def screen_buttons(assigns) do
    ~H"""
    <div id="view-scale" class="sv-scale join shrink-0" role="group" aria-label="Size of the drawing">
      <button
        :for={
          {value, label, title} <- [
            {"fit", "Fit", "The whole drawing on the screen"},
            {"full", "100 %", "The drawing at its natural size"}
          ]
        }
        id={"view-scale-" <> value}
        type="button"
        phx-hook="ViewChoice"
        data-choice="scale"
        data-value={value}
        title={title}
        class="btn btn-xs join-item border-line font-normal aria-pressed:z-1 aria-pressed:border-primary aria-pressed:bg-primary/15 aria-pressed:text-primary"
      >
        {label}
      </button>
    </div>
    <button
      id="view-fullscreen"
      type="button"
      phx-hook="Fullscreen"
      title="Fullscreen"
      aria-label="Fullscreen"
      class="sv-fullscreen btn btn-xs btn-ghost btn-square shrink-0"
    >
      <.icon name="hero-arrows-pointing-out-micro" class="size-4 in-aria-pressed:hidden" />
      <.icon name="hero-arrows-pointing-in-micro" class="hidden size-4 in-aria-pressed:inline-block" />
    </button>
    """
  end

  attr :text, :string, default: nil

  @doc """
  The system's description in the header's row, which it takes what is left of:
  cut off where that ends, whole in the tooltip. Without one, the space.
  """
  def header_description(assigns) do
    ~H"""
    <span
      title={@text}
      data-description
      class={
        [
          "grow truncate text-sm text-muted",
          # some of it stays, to point at for the tooltip
          if(@text in [nil, ""], do: "min-w-0 basis-0", else: "min-w-10 basis-full xl:basis-0")
        ]
      }
    >
      {@text}
    </span>
    """
  end
end
