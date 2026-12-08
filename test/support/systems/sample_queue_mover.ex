defmodule SecantServiceWeb.TestSystems.SampleQueue.Mover do
  @moduledoc """
  Test component of the `SampleQueue` view: counts the clicks on its button,
  and with each runs `_move` with an argument built from the count.
  """
  use Phoenix.LiveComponent

  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Widgets

  @role "queue"
  @command "_move"

  @impl true
  def mount(socket), do: {:ok, assign(socket, :clicks, 0)}

  # `sys` is new on every value update: what the template shows is assigned
  # piece by piece, so only a piece that changed is sent
  @impl true
  def update(%{id: id, sys: sys}, socket) do
    target = Widgets.command_target(@role, @command)

    {:ok,
     socket
     |> assign(:id, id)
     |> assign(:sys, sys)
     |> assign(:enabled, sys.mode == :live and sys.writable?)
     |> assign(:run, sys.writes[target])
     |> assign(:invalid, get_in(sys.drafts, [target, :error]))}
  end

  @impl true
  def handle_event("move", _params, socket) do
    arg = Jason.encode!(%{ids: ["a"], position: socket.assigns.clicks})
    SystemView.run_command(socket.assigns.sys, @role, @command, arg)
    {:noreply, update(socket, :clicks, &(&1 + 1))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="flex items-center gap-2">
      <button
        id={@id <> "-move"}
        type="button"
        class="btn btn-sm"
        phx-click="move"
        phx-target={@myself}
        disabled={not @enabled}
      >
        Move
      </button>
      <span id={@id <> "-clicks"}>{@clicks}</span>
      <span :if={@invalid} id={@id <> "-invalid"} class="text-error">{@invalid}</span>
      <span id={@id <> "-run"}>{run_text(@run)}</span>
    </div>
    """
  end

  defp run_text({:pending, _ref}), do: "Running…"
  defp run_text({:ok, summary}), do: summary
  defp run_text({:error, message}), do: message
  defp run_text(nil), do: ""
end
