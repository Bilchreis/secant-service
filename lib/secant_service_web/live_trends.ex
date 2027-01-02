defmodule SecantServiceWeb.LiveTrends do
  @moduledoc """
  Loads the last minutes of the live trends of a page
  (`SecantServiceWeb.Components.Sparkline`) together.

  A dashboard has a trend on every card. Each asks its page for its readings
  (`request/2`), and the page reads those of all trends of one render in one
  query, instead of several per card. Once the browser hooks mount, they
  announce themselves in one `"live-trends-ready"` event and receive their
  histories back in one `"live-trends-init"` push event instead of one
  roundtrip per card. A LiveView with live trends has this module as an
  `on_mount` hook.

  The trends of a recorded time are loaded by
  `SecantServiceWeb.SystemView.History.Trends`.
  """

  import Phoenix.LiveView

  alias SecantService.PlotDB.Trends
  alias SecantServiceWeb.Components.Sparkline

  require Logger

  # as wide as what the browser draws on a card can tell apart
  @bucket_ms 5_000
  # drop unclaimed loaded entries from abandoned views after this long
  @cache_ttl_ms 30_000

  @doc """
  Asks the page for the readings of the trend `id`: `params` as
  `%{series:, id:, held:}`, see `SecantService.PlotDB.Trends.load/5`.
  """
  def request(id, params) do
    ref = make_ref()
    send(self(), {__MODULE__, :want, id, {ref, params}})
    ref
  end

  @doc """
  Notifies the page that a single `Sparkline` component announced `"spark-ready"`
  directly (used by tests or unbatched callers), so its history goes out as
  `"spark-init-<id>"`.
  """
  def single_ready(id, ref) do
    send(self(), {__MODULE__, :single_ready, id, ref})
    :ok
  end

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> put_private(:live_trends, initial_state())
     |> attach_hook(:live_trends, :handle_info, &handle_info/2)
     |> attach_hook(:live_trends, :handle_event, &handle_event/3)
     |> attach_hook(:live_trends, :handle_async, &handle_async/3)}
  end

  defp initial_state do
    %{
      pending: %{},
      latest: %{},
      params: %{},
      loaded: %{},
      ready_batched: MapSet.new(),
      ready_single: MapSet.new()
    }
  end

  # The trends of one render have all asked before the page gets to `:load`.
  defp handle_info({__MODULE__, :want, id, {ref, params}}, socket) do
    state = socket.private.live_trends
    if state.pending == %{}, do: send(self(), {__MODULE__, :load})

    state = %{
      state
      | pending: Map.put(state.pending, id, {ref, params}),
        latest: Map.put(state.latest, id, ref),
        params: Map.put(state.params, id, params),
        loaded: Map.delete(state.loaded, id),
        ready_batched: MapSet.delete(state.ready_batched, id),
        ready_single: MapSet.delete(state.ready_single, id)
    }

    {:halt, put_private(socket, :live_trends, state)}
  end

  defp handle_info({__MODULE__, :load}, socket) do
    state = socket.private.live_trends
    wants = state.pending

    if wants == %{} do
      {:halt, socket}
    else
      cutoff = System.monotonic_time(:millisecond) - @cache_ttl_ms
      state = prune_stale(%{state | pending: %{}}, cutoff)

      {:halt,
       socket
       |> put_private(:live_trends, state)
       |> start_async({__MODULE__, wants}, fn -> load(wants) end)}
    end
  end

  defp handle_info({__MODULE__, :single_ready, id, _ref}, socket) do
    state = socket.private.live_trends

    case Map.pop(state.loaded, id) do
      {{_ref, _at, history}, loaded} ->
        state = %{state | loaded: loaded}

        {:halt,
         socket
         |> put_private(:live_trends, state)
         |> push_event("spark-init-#{id}", history)}

      {nil, _loaded} ->
        state =
          cond do
            Map.has_key?(state.latest, id) ->
              %{state | ready_single: MapSet.put(state.ready_single, id)}

            Map.has_key?(state.params, id) ->
              state = enqueue_reload(state, id)
              %{state | ready_single: MapSet.put(state.ready_single, id)}

            true ->
              state
          end

        {:halt, put_private(socket, :live_trends, state)}
    end
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp handle_event("live-trends-ready", %{"ids" => ids}, socket) when is_list(ids) do
    {state, batch} = Enum.reduce(ids, {socket.private.live_trends, %{}}, &collect_ready/2)
    socket = put_private(socket, :live_trends, state)
    socket = if batch == %{}, do: socket, else: push_event(socket, "live-trends-init", batch)
    {:halt, socket}
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp collect_ready(id, {st, batch}) when is_binary(id) do
    case Map.pop(st.loaded, id) do
      {{_ref, _at, history}, loaded} ->
        {%{st | loaded: loaded}, Map.put(batch, id, history)}

      {nil, _loaded} ->
        {mark_ready_batched(st, id), batch}
    end
  end

  defp collect_ready(_other, acc), do: acc

  defp mark_ready_batched(st, id) do
    cond do
      Map.has_key?(st.latest, id) ->
        %{st | ready_batched: MapSet.put(st.ready_batched, id)}

      Map.has_key?(st.params, id) ->
        st = enqueue_reload(st, id)
        %{st | ready_batched: MapSet.put(st.ready_batched, id)}

      true ->
        st
    end
  end

  defp handle_async({__MODULE__, wants}, result, socket) do
    points =
      case result do
        {:ok, points} ->
          points

        {:exit, reason} ->
          Logger.warning("Loading the live trends failed: #{inspect(reason)}")
          nil
      end

    now = System.monotonic_time(:millisecond)

    {state, batched_push, single_pushes} =
      Enum.reduce(wants, {socket.private.live_trends, %{}, []}, fn entry, acc ->
        deliver_loaded(entry, points, now, acc)
      end)

    socket = put_private(socket, :live_trends, state)

    socket =
      if batched_push == %{},
        do: socket,
        else: push_event(socket, "live-trends-init", batched_push)

    socket =
      Enum.reduce(single_pushes, socket, fn {id, history}, sock ->
        push_event(sock, "spark-init-#{id}", history)
      end)

    {:halt, socket}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp deliver_loaded({id, {ref, params}}, points, now, {st, batched, singles}) do
    if Map.get(st.latest, id) == ref do
      history = if(points, do: lines(params, points), else: %{})

      route_loaded(
        %{st | latest: Map.delete(st.latest, id)},
        id,
        ref,
        now,
        history,
        batched,
        singles
      )
    else
      {st, batched, singles}
    end
  end

  defp route_loaded(st, id, ref, now, history, batched, singles) do
    cond do
      MapSet.member?(st.ready_batched, id) ->
        {%{st | ready_batched: MapSet.delete(st.ready_batched, id)},
         Map.put(batched, id, history), singles}

      MapSet.member?(st.ready_single, id) ->
        {%{st | ready_single: MapSet.delete(st.ready_single, id)}, batched,
         [{id, history} | singles]}

      true ->
        {%{st | loaded: Map.put(st.loaded, id, {ref, now, history})}, batched, singles}
    end
  end

  defp enqueue_reload(state, id) do
    if state.pending == %{}, do: send(self(), {__MODULE__, :load})
    ref = make_ref()
    params = Map.fetch!(state.params, id)

    %{
      state
      | pending: Map.put(state.pending, id, {ref, params}),
        latest: Map.put(state.latest, id, ref)
    }
  end

  defp prune_stale(state, cutoff) do
    {stale, kept} =
      Map.split_with(state.loaded, fn {_id, {_ref, at, _history}} -> at < cutoff end)

    stale_ids = Map.keys(stale)

    %{
      state
      | loaded: kept,
        params: Map.drop(state.params, stale_ids)
    }
  end

  defp lines(params, points) do
    Map.new(params, fn %{series: series, id: id} ->
      {series, compress_step_runs(points[id] || [])}
    end)
  end

  # For a step-end line, interior points of a flat run (prev.v == cur.v == next.v)
  # neither change the drawn path nor the held hover value at any timestamp.
  defp compress_step_runs([first | rest]), do: [first | do_compress_step(rest, first)]
  defp compress_step_runs([]), do: []

  defp do_compress_step([last], _prev), do: [last]

  defp do_compress_step([[_t, v] | [[_nt, v] | _] = rest], [_pt, v] = prev),
    do: do_compress_step(rest, prev)

  defp do_compress_step([cur | rest], _prev), do: [cur | do_compress_step(rest, cur)]
  defp do_compress_step([], _prev), do: []

  defp load(wants) do
    params = for {_id, {_ref, params}} <- wants, param <- params, do: param
    ids = params |> Enum.map(& &1.id) |> Enum.uniq()
    held = for(%{id: id, held: true} <- params, uniq: true, do: id)
    now = System.os_time(:millisecond)

    Trends.load(ids, held, now - Sparkline.window_ms(), now, @bucket_ms)
  end
end
