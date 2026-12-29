defmodule SecantServiceWeb.LiveTrends do
  @moduledoc """
  Loads the last minutes of the live trends of a page
  (`SecantServiceWeb.Components.Sparkline`) together.

  A dashboard has a trend on every card. Each asks its page for its readings
  (`request/2`), and the page reads those of all trends of one render in one
  query, instead of several per card. A LiveView with live trends has this
  module as an `on_mount` hook.

  The trends of a recorded time are loaded by
  `SecantServiceWeb.SystemView.History.Trends`.
  """

  import Phoenix.LiveView

  alias SecantService.PlotDB.Trends
  alias SecantServiceWeb.Components.Sparkline

  require Logger

  # as wide as what the browser draws on a card can tell apart
  @bucket_ms 5_000

  @doc """
  Asks the page for the readings of the trend `id`: `params` as
  `%{id:, held:}`, see `SecantService.PlotDB.Trends.load/5`. They come as
  `send_update(Sparkline, id: id, loaded: {ref, points})`, with the reference
  returned here, and nil for the points when the load failed.
  """
  def request(id, params) do
    ref = make_ref()
    send(self(), {__MODULE__, :want, id, {ref, params}})
    ref
  end

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> put_private(:live_trends, %{})
     |> attach_hook(:live_trends, :handle_info, &handle_info/2)
     |> attach_hook(:live_trends, :handle_async, &handle_async/3)}
  end

  # The trends of one render have all asked before the page gets to `:load`.
  defp handle_info({__MODULE__, :want, id, want}, socket) do
    wants = socket.private.live_trends
    if wants == %{}, do: send(self(), {__MODULE__, :load})
    {:halt, put_private(socket, :live_trends, Map.put(wants, id, want))}
  end

  defp handle_info({__MODULE__, :load}, socket) do
    wants = socket.private.live_trends

    {:halt,
     socket
     |> put_private(:live_trends, %{})
     |> start_async({__MODULE__, wants}, fn -> load(wants) end)}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp handle_async({__MODULE__, wants}, result, socket) do
    points =
      case result do
        {:ok, points} ->
          points

        {:exit, reason} ->
          Logger.warning("Loading the live trends failed: #{inspect(reason)}")
          nil
      end

    for {id, {ref, _params}} <- wants,
        do: send_update(Sparkline, id: id, loaded: {ref, points})

    {:halt, socket}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp load(wants) do
    params = for {_id, {_ref, params}} <- wants, param <- params, do: param
    ids = params |> Enum.map(& &1.id) |> Enum.uniq()
    held = for(%{id: id, held: true} <- params, uniq: true, do: id)
    now = System.os_time(:millisecond)

    Trends.load(ids, held, now - Sparkline.window_ms(), now, @bucket_ms)
  end
end
