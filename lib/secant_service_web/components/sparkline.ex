defmodule SecantServiceWeb.Components.Sparkline do
  @moduledoc """
  Trend of a module's `value` (and numeric `target`), or of any other numeric parameter, over
  10 minutes, drawn by the `Sparkline` JS hook.

  The page that renders it loads the history of all its trends together
  (`SecantServiceWeb.LiveTrends`, `SecantServiceWeb.SystemView.History.Trends`) and passes on
  the readings of each plot-data batch. The server keeps no readings once they are sent.

  ## Assigns

    * `value_param`, `target_param`: the parameters; a target that is nil or not numeric is
      left out. A `value_param` other than `value` is taken as recorded only when it changes,
      so its trend starts with the reading in force;
    * `height`: in pixels, 32 unless given;
    * `at`: nil for the live trend. A time (Unix ms) shows the recorded 10 minutes before it.
      The browser gets a longer stretch and follows the time in it by itself.
  """
  use Phoenix.LiveComponent

  import SecantService.Util, only: [is_node_time: 1, node_time_ms: 1]

  alias SecantServiceWeb.LiveTrends
  alias SecantServiceWeb.ValueFormat

  @window_ms 10 * 60 * 1000

  def window_ms, do: @window_ms

  @impl true
  # what the page loaded for a recorded time (nil: it failed; the next time asks again)
  def update(%{stretch: stretch}, socket) do
    socket = assign(socket, asked: false, stretch: nil)

    cond do
      socket.assigns.at == nil -> {:ok, socket}
      stretch == nil -> {:ok, clear(socket)}
      holds?({stretch.from, stretch.to}, socket.assigns.at) -> {:ok, take(socket, stretch)}
      true -> {:ok, follow(socket)}
    end
  end

  # what the page loaded for a live trend (nil: it failed), unless the card has asked again or
  # shows another time by now
  def update(%{loaded: {ref, points}}, socket) do
    %{at: at, loading: loading, params: params} = socket.assigns

    if at == nil and loading == ref,
      do: {:ok, loaded(socket, if(points, do: lines(params, points), else: %{}))},
      else: {:ok, socket}
  end

  def update(%{append: reports, series: series}, socket) do
    points = to_points(reports)

    socket =
      if points == [] or series not in socket.assigns.series or socket.assigns.at != nil do
        socket
      else
        push_event(socket, "spark-add-#{socket.assigns.id}", %{s: series, p: points})
      end

    {:ok, socket}
  end

  def update(%{value_param: value_param} = assigns, socket) do
    params = [{"value", value_param} | target_series(assigns[:target_param])]
    ids = Enum.map(params, fn {_, p} -> p.id end)
    at = assigns[:at]

    socket =
      assign(socket, height: assigns[:height] || 32, offline: assigns[:offline] || false)

    cond do
      socket.assigns[:param_ids] != ids ->
        socket =
          socket
          |> assign(:id, assigns.id)
          |> assign(:param_ids, ids)
          |> assign(:params, params)
          |> assign(:series, Enum.map(params, &elem(&1, 0)))
          |> assign(:name, value_param.name)
          |> assign(:unit, ValueFormat.unit(value_param.datainfo))
          |> assign(:limits, limits(value_param.datainfo))
          |> assign(:at, at)
          |> assign(:history, nil)
          |> assign(:client_ready, false)
          |> assign(loading: nil, asked: false, stretch: nil)

        {:ok, if(at, do: follow(socket), else: load(socket))}

      socket.assigns.at != at ->
        {:ok, socket |> assign(:at, at) |> follow()}

      true ->
        {:ok, socket}
    end
  end

  defp target_series(%{datainfo: datainfo} = param),
    do: if(ValueFormat.numeric?(datainfo), do: [{"target", param}], else: [])

  defp target_series(_none), do: []

  # `loading` is the request waited for
  defp load(socket) do
    if connected?(socket) do
      ref = LiveTrends.request(socket.assigns.id, wanted(socket.assigns.params))
      assign(socket, :loading, ref)
    else
      socket
    end
  end

  # asks the page for another stretch when the window that ends at `at` is not in this one
  defp follow(%{assigns: %{at: at, stretch: stretch, asked: asked}} = socket) do
    if holds?(stretch, at) or asked or not connected?(socket) do
      socket
    else
      send(self(), {:sv_trend, socket.assigns.id, wanted(socket.assigns.params)})
      # what waits for the browser is for an earlier time
      assign(socket, asked: true, history: nil)
    end
  end

  defp holds?({from, to}, at), do: from <= at - @window_ms and at <= to
  defp holds?(nil, _at), do: false

  defp wanted(params),
    do:
      for(
        {series, param} <- params,
        do: %{series: series, id: param.id, held: held?(series, param)}
      )

  # only recorded when it changes: its line starts with the reading in force
  defp held?(series, param), do: series == "target" or param.name != "value"

  # the browser draws `end` until it hears of a newer time
  defp take(socket, %{from: from, to: to, points: points}) do
    %{params: params, at: at} = socket.assigns
    held = for {series, param} <- params, held?(series, param), do: series

    socket
    |> assign(:stretch, {from, to})
    |> assign(
      :history,
      Map.merge(lines(params, points), %{from: from, to: to, end: at, held: held})
    )
    |> maybe_push_history()
  end

  # After a failed load no trend, rather than the one of an earlier time. A browser that is not
  # ready yet asks again once it is.
  defp clear(%{assigns: %{client_ready: true, at: at, params: params}} = socket) do
    lines = Map.new(params, fn {series, _param} -> {series, []} end)

    socket
    |> assign(:history, Map.merge(lines, %{from: at - @window_ms, to: at, end: at, held: []}))
    |> maybe_push_history()
  end

  defp clear(socket), do: assign(socket, :history, nil)

  @doc """
  The datainfo's `{min, max}` (either may be nil), by which the hook keeps noise from filling
  the whole card. Placeholder bounds like ±2^31 or ±1e308 are dropped.
  """
  def limits(datainfo) do
    {bound(datainfo["min"]), bound(datainfo["max"])}
  end

  defp bound(v) when is_number(v) and abs(v) < 1.0e9, do: v
  defp bound(_), do: nil

  @doc "`[[value, %{t: seconds}], ...]` as `[[ms, value], ...]`, without what is no number."
  def to_points(reports) do
    Enum.flat_map(reports, fn
      [value, %{t: t}] when is_node_time(t) ->
        case number(value) do
          nil -> []
          v -> [[node_time_ms(t), v]]
        end

      _ ->
        []
    end)
  end

  defp number(v) when is_number(v), do: v
  defp number(_), do: nil

  defp lines(params, points) do
    Map.new(params, fn {series, param} -> {series, points[param.id] || []} end)
  end

  defp loaded(socket, history),
    do: socket |> assign(history: history, loading: nil) |> maybe_push_history()

  # the hook announces itself; the history goes out once both sides are ready
  @impl true
  def handle_event("spark-ready", _params, socket) do
    socket = assign(socket, :client_ready, true)

    case socket.assigns do
      %{history: %{}} ->
        {:noreply, maybe_push_history(socket)}

      %{at: nil} ->
        LiveTrends.single_ready(socket.assigns.id, socket.assigns.loading)
        {:noreply, socket}

      _ ->
        {:noreply, socket |> assign(:stretch, nil) |> follow()}
    end
  end

  defp maybe_push_history(%{assigns: %{client_ready: true, history: history}} = socket)
       when is_map(history) do
    # the time may have moved on in the stretch before the browser was ready
    %{stretch: stretch, at: at} = socket.assigns
    history = if holds?(stretch, at), do: %{history | end: at}, else: history

    socket
    |> assign(:history, nil)
    |> push_event("spark-init-#{socket.assigns.id}", history)
  end

  defp maybe_push_history(socket), do: socket

  defp label(name, series, at) do
    what =
      cond do
        "target" in series -> "trend of value and target"
        name == "value" -> "trend"
        true -> "trend of #{name}"
      end

    span = if at, do: "the 10 minutes before the shown time", else: "the last 10 minutes"
    "#{what} over #{span}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="Sparkline"
      phx-update="ignore"
      data-batched-ready={@at == nil && "true"}
      data-window-ms={window_ms()}
      data-label={@name}
      data-offline={@offline}
      data-unit={@unit}
      data-min={elem(@limits, 0)}
      data-max={elem(@limits, 1)}
      class="relative"
      style={"height: #{@height}px"}
      role="img"
      aria-label={label(@name, @series, @at)}
    >
      <div
        data-role="empty"
        class="absolute inset-x-0 top-1/2 border-t border-dashed border-line"
      >
      </div>
      <div data-role="chart" class="absolute inset-0"></div>
    </div>
    """
  end
end
