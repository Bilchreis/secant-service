defmodule SecantServiceWeb.Components.HistoryDB do
  @moduledoc """
  The history of a module or parameter: a chart of its recorded readings, or a
  table for values that are not plotted.

  The page that renders it forwards the node's live data from
  `SecantService.PlotCache`: `value_update` for the plotted parameters,
  `recording` when recording stops or resumes, and, for a channel's plot
  given an `activity_source`, `activity_status` with its controller's status
  reports. These step the acquisition activity strip
  (`SecantService.PlotDB.Activity`), pushed as `activity-chart-<id>` with the
  entry a report closed and the one now open, only when the state changes.

  `offline`, `{:live | :historical, tooltip}`, marks the plot of a node that
  is disconnected or was not recorded at the time shown; it can change at any time and loads nothing.
  """

  use Phoenix.LiveComponent
  use SecantServiceWeb, :verified_routes
  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.SystemViewComponents.OfflineMark
  require Logger
  alias Phoenix.LiveView.AsyncResult
  alias Phoenix.LiveView.JS
  alias SecantService.AcquisitionData
  alias SecantService.AcquisitionRecorder.Common, as: AcqCommon
  alias SecantService.PlotDB
  alias SecantService.PlotDB.Activity
  alias SecantService.PlotDB.Builders
  alias SecantService.PlotDB.DTypes.ArrayLatest
  alias SecantService.PlotDB.DTypes.Struct, as: StructDType
  alias SecantService.PlotDB.TimePlot
  alias SecantService.PlotDB.Window
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  defp get_tabledata(secop_obj, params \\ %{}) do
    parameter = get_parameter(secop_obj)

    # Ensure default pagination parameters are set
    params_with_defaults = Map.merge(%{limit: 20, page: 1, order_by: ["-timestamp"]}, params)

    case SecNodes.browse_readings(parameter, params_with_defaults) do
      {:ok, {parameter_values, meta}} ->
        {:ok, %{table_data: %{parameter_values: parameter_values, meta: meta}}}

      {:error, reason} ->
        Logger.error("Error fetching parameter values: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:chart_height, 340)
     |> assign(:gap_events, [])
     |> assign(:acquisition_source, nil)
     |> assign(:activity_source, nil)
     |> assign(:activity_state, Activity.unknown())
     |> assign(:activity_events, [])
     |> assign(:activity_stopped_at, nil)
     |> assign(:acquisition_eligible?, false)
     |> assign(:data_source, :value)
     |> assign(:user_chose_source, nil)
     |> assign(:acq_refreshing?, false)
     |> assign(:acq_refresh_pending?, false)
     |> assign(:live_range_from, nil)
     # the ⇄ time range slider; the history view's session bar replaces it
     |> assign(:range_slider, true)}
  end

  defp chart_height(%{option: %{_structFields: fields}}, base) when is_map(fields) do
    max(map_size(fields) * 80, base)
  end

  defp chart_height(plot, base), do: max(TimePlot.min_height(plot), base)

  defp get_parameter(secop_obj) do
    case secop_obj do
      %SecantService.SecNodes.Parameter{} = param ->
        param

      %SecantService.SecNodes.Module{} = module ->
        Enum.find(module.parameters, nil, fn param -> param.name == "value" end)
    end
  end

  # Resolves a plot's parameter name (e.g. "target") back to its %Parameter{} struct.
  # A bare %Parameter{} secop_obj only ever has itself, regardless of the name PlotDB
  # reports (e.g. array-heatmap plots report "value" for a parameter that isn't named that).
  defp resolve_param(%SecantService.SecNodes.Parameter{} = param, _name), do: param

  defp resolve_param(%SecantService.SecNodes.Module{} = module, name),
    do: Builders.find_param(module, name)

  defp async_result_value(%AsyncResult{ok?: true, result: result}), do: result
  defp async_result_value(_), do: nil

  # Rebuild the plot as the latest-reading plot. The old chart stays up
  # meanwhile (`:rebuilding_plot` holds back updates into it); a newer
  # rebuild replaces a running one.
  defp rebuild_as_latest(socket, param, latest_fun) do
    secop_obj = socket.assigns.secop_obj
    spec = socket.assigns[:plot_spec]

    socket
    |> assign(:rebuilding_plot, true)
    |> assign(:rebuild_param, param)
    |> cancel_async(:load_plot)
    # heatmap history still loading would only go into the replaced chart
    |> cancel_async(:fetch_chart_range)
    |> start_async(:load_plot, fn ->
      # a rebuild is a reload: a labelled array reads its labels again
      param |> ArrayLatest.plot(latest_fun.()) |> PlotDB.put_index_labels(secop_obj, spec)
    end)
  end

  def tabular?(%SecantService.SecNodes.Module{} = module) do
    if get_parameter(module) do
      true
    else
      false
    end
  end

  def tabular?(%SecantService.SecNodes.Parameter{} = _parameter) do
    true
  end

  @impl true
  def update(%{secop_obj: secop_obj} = assigns, socket) do
    initialized = socket.assigns[:initialised] || false
    socket = assign(socket, :offline, assigns[:offline])

    socket =
      if Map.has_key?(assigns, :range_slider),
        do: assign(socket, :range_slider, assigns.range_slider),
        else: socket

    socket =
      if initialized do
        socket
      else
        socket =
          socket
          |> assign(:table_data, nil)
          |> assign(:plot, nil)
          |> assign(:calibration_plot, nil)

        plot_mode = assigns[:plot_mode] || :live
        # a system role's custom module plot (see SecantServiceWeb.SystemRole)
        plot_spec = assigns[:plot_spec]
        acq_source = assigns[:acquisition_source]
        act_source = assigns[:activity_source]
        acq_eligible? = acquisition_eligible?(acq_source, plot_mode, plot_spec)
        initial_source = if acq_eligible?, do: :acquisition, else: :value

        ifclass =
          case secop_obj do
            %SecantService.SecNodes.Parameter{} = _param -> nil
            %SecantService.SecNodes.Module{} = module -> module.highest_interface_class
          end

        socket =
          cond do
            PlotDB.plottable?(secop_obj) or acq_eligible? or
                (plot_spec != nil and PlotDB.drawable?(secop_obj, plot_spec)) ->
              assign(socket, :display_mode, :graph)
              |> assign(:plottable, true)
              |> assign(:plot_mode, plot_mode)
              |> assign(:acquisition_source, acq_source)
              |> assign(:acquisition_eligible?, acq_eligible?)
              |> assign(:data_source, initial_source)
              |> assign(:plot, AsyncResult.loading())
              |> assign(:activity_source, act_source)
              |> start_async(:load_plot, fn ->
                secop_obj
                |> init_plot(plot_mode, plot_spec, acq_source, acq_eligible?, nil)
                |> with_activity(act_source, plot_mode)
              end)

            tabular?(secop_obj) ->
              assign(socket, :display_mode, :table)
              |> assign(:plottable, false)
              |> assign(:plot_mode, plot_mode)
              |> assign(:acquisition_source, acq_source)
              |> assign(:acquisition_eligible?, false)
              |> assign(:data_source, :value)
              |> assign_async(:table_data, fn -> get_tabledata(secop_obj) end)

            true ->
              assign(socket, :display_mode, :empty)
              |> assign(:plottable, false)
              |> assign(:plot_mode, plot_mode)
              |> assign(:acquisition_source, acq_source)
              |> assign(:acquisition_eligible?, false)
              |> assign(:data_source, :value)
          end

        socket
        |> assign(:initialised, true)
        |> assign(:base_height, assigns[:height] || 340)
        |> assign(:chart_height, assigns[:height] || 340)
        |> assign(:id, assigns.id)
        |> assign(:class, assigns.class)
        |> assign(:parameter, get_parameter(secop_obj))
        |> assign(:secop_obj, secop_obj)
        |> assign(:plot_spec, plot_spec)
        |> assign(:interface_class, ifclass)
      end

    {:ok, socket}
  end

  # An incremental acquisition cycle opened, stored chunks, or finalised.
  def update(%{acquisition_update: _cycle_id}, socket) do
    socket =
      cond do
        not (socket.assigns[:initialised] || false) or
          socket.assigns[:plot_mode] != :live or
          socket.assigns[:display_mode] != :graph or
          not socket.assigns[:acquisition_eligible?] or
            socket.assigns.acquisition_source.mode != :incremental ->
          socket

        socket.assigns.data_source == :value ->
          # Auto-switch from fallback Value to Acquisition once the first
          # samples arrive, unless the user explicitly chose Value.
          if socket.assigns.user_chose_source == nil and
               match?(%AsyncResult{ok?: true}, socket.assigns.plot) and
               AcquisitionData.has_data?(socket.assigns.acquisition_source) do
            socket
            |> assign(:data_source, :acquisition)
            |> assign(:live_range_from, nil)
            |> reload_plot()
          else
            socket
          end

        not match?(%AsyncResult{ok?: true}, socket.assigns.plot) or
            socket.assigns.acq_refreshing? ->
          assign(socket, :acq_refresh_pending?, true)

        true ->
          start_acquisition_refresh(socket)
      end

    {:ok, socket}
  end

  # The controller's status reports (`SecantService.PlotCache`), for the
  # activity strip of a channel's plot.
  def update(%{activity_status: reports}, socket) do
    stopped_at = socket.assigns[:activity_stopped_at]

    socket =
      for report <- reports, reading = status_reading(report), reduce: socket do
        socket -> activity_event(socket, {:status, after_stop(reading, stopped_at)})
      end

    {:ok, socket}
  end

  # Recording of the node stopped or resumed (`SecantService.PlotCache`):
  # a live plot that has gaps (number lines, numeric arrays) opens or
  # closes a gap there. Events that arrive while the plot loads are pushed
  # after it. An open carries why recording stopped, for the gap's readout.
  def update(%{recording: {kind, ms, reason}}, socket) do
    event = %{
      kind: if(kind == :stopped, do: "open", else: "close"),
      ms: ms,
      # when the server sent it, to order it against loaded gaps
      at: System.os_time(:millisecond)
    }

    event = if reason, do: Map.put(event, :reason, to_string(reason)), else: event

    # the strip: a stop ends what is known, until the first status after it
    socket =
      if kind == :stopped,
        do: socket |> assign(:activity_stopped_at, ms) |> activity_event({:stopped, ms}),
        else: socket

    socket =
      cond do
        socket.assigns[:plot_mode] != :live or not socket.assigns[:plottable] ->
          socket

        not socket.assigns.plot.ok? or socket.assigns[:rebuilding_plot] ->
          update(socket, :gap_events, &(&1 ++ [event]))

        match?(%{option: %{_gaps: _}}, socket.assigns.plot.result) ->
          push_event(socket, "gap-chart-#{socket.assigns.id}", event)

        true ->
          socket
      end

    {:ok, socket}
  end

  def update(%{value_update: value_update_list, parameter: parameter} = _assigns, socket) do
    # a historical plot draws what is stored; it takes no live readings
    socket =
      if socket.assigns.plottable and socket.assigns.plot_mode == :live and
           socket.assigns.plot.ok? and
           parameter in PlotDB.drawn_params(socket.assigns.plot.result, socket.assigns.secop_obj) do
        datapoints =
          for [value, %{t: timestamp}] <- value_update_list, do: {value, trunc(timestamp * 1000)}

        live_update(socket, parameter, datapoints)
      else
        socket
      end

    socket =
      if socket.assigns[:display_mode] == :calibration &&
           parameter in [
             "_forward_calibration_coefficients",
             "_inverse_calibration_coefficients",
             "_forward_calib_coeff",
             "_inverse_calib_coeff"
           ] do
        secop_obj = socket.assigns.secop_obj

        start_async(socket, :reload_calibration_plot, fn ->
          PlotDB.calibration_plot(secop_obj)
        end)
      else
        socket
      end

    {:ok, socket}
  end

  defp live_update(socket, _parameter, []), do: socket

  defp live_update(socket, parameter, datapoints) do
    plot = socket.assigns.plot.result

    cond do
      # the array got too long for the heatmap: rebuild as latest-reading
      # plot. The old chart stays up meanwhile; a newer long reading
      # restarts the rebuild (only the last start_async result is used).
      latest = PlotDB.outgrown(plot, parameter, datapoints) ->
        param = resolve_param(socket.assigns.secop_obj, parameter)
        rebuild_as_latest(socket, param, fn -> latest end)

      # while rebuilding, a newer reading of the rebuilt parameter
      # restarts the rebuild from it; nothing goes into the old heatmap
      socket.assigns[:rebuilding_plot] ->
        case {socket.assigns[:rebuild_param], Enum.filter(datapoints, &is_list(elem(&1, 0)))} do
          {%{name: ^parameter} = param, [_ | _] = readings} ->
            rebuild_as_latest(socket, param, fn -> List.last(readings) end)

          _ ->
            socket
        end

      true ->
        update = PlotDB.trace_updates(plot, datapoints, parameter)
        push_event(socket, "extend-chart-#{socket.assigns.id}", update)
    end
  end

  @impl true
  # Time slider of a long-array plot: load the reading at (or just before) `t`.
  def handle_event("fetch-array-reading", %{"t" => t}, socket) when is_integer(t) do
    with %AsyncResult{ok?: true, result: %{plot_type: :array_latest, _array_param: name}} <-
           socket.assigns.plot,
         %{} = param <- resolve_param(socket.assigns.secop_obj, name) do
      {:noreply,
       start_async(socket, :array_reading, fn ->
         case ArrayLatest.fetch_at(param, t) do
           # none at that time (or none readable): an empty plot, not the one
           # shown before
           nil -> %{requested: t, t: nil, n: 0, shown: 0, data: []}
           reading -> Map.put(ArrayLatest.snapshot(reading), :requested, t)
         end
       end)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("fetch-array-reading", _params, socket), do: {:noreply, socket}

  # the chart is about to be replaced by the latest-reading plot
  def handle_event("fetch-chart-range", _params, %{assigns: %{rebuilding_plot: true}} = socket),
    do: {:noreply, socket}

  def handle_event(
        "fetch-chart-range",
        %{"from" => from_ms, "to" => to_ms} = params,
        %{assigns: %{plot: %AsyncResult{ok?: true, result: plot}}} = socket
      )
      when (is_number(from_ms) or is_nil(from_ms)) and is_number(to_ms) do
    req = params["req"]
    secop_obj = socket.assigns.secop_obj
    act_source = socket.assigns.activity_source
    {from_ms, to_ms} = Window.clamp_range(from_ms, to_ms)

    socket =
      socket
      |> maybe_widen_live_range(plot, from_ms)
      |> cancel_async(:fetch_chart_range)
      |> assign(:range_req, req)
      |> start_async(:fetch_chart_range, fn ->
        secop_obj
        |> Window.fetch_range(plot, from_ms, to_ms, req)
        |> add_activity(plot, act_source, {from_ms, to_ms})
      end)

    {:noreply, socket}
  end

  def handle_event("fetch-chart-range", _params, socket), do: {:noreply, socket}

  def handle_event("cancel-chart-range", _params, socket),
    do: {:noreply, cancel_async(socket, :fetch_chart_range)}

  def handle_event(
        "fetch-chart-window",
        %{"from" => from_ms, "to" => to_ms, "req" => req} = params,
        %{assigns: %{plot: %AsyncResult{ok?: true, result: %{option: %{_windowFetch: _}} = plot}}} =
          socket
      )
      when is_number(from_ms) and is_number(to_ms) and from_ms <= to_ms do
    secop_obj = socket.assigns.secop_obj
    envelope = envelope_flag(params)
    gen = gen(params)
    act_source = socket.assigns.activity_source
    {from_ms, to_ms} = Window.clamp_range(from_ms, to_ms)

    socket =
      socket
      |> cancel_async(:fetch_chart_window)
      |> assign(:window_req, req)
      |> start_async(:fetch_chart_window, fn ->
        secop_obj
        |> Window.fetch_window(plot, from_ms, to_ms, envelope: envelope, req: req, gen: gen)
        |> add_activity(plot, act_source, {from_ms, to_ms})
      end)

    {:noreply, socket}
  end

  def handle_event("fetch-chart-window", _params, socket), do: {:noreply, socket}

  def handle_event(
        "fetch-chart-overview",
        params,
        %{assigns: %{plot: %AsyncResult{ok?: true, result: %{option: %{_windowFetch: _}} = plot}}} =
          socket
      ) do
    secop_obj = socket.assigns.secop_obj
    envelope = envelope_flag(params)
    gen = gen(params)
    act_source = socket.assigns.activity_source

    socket =
      socket
      |> assign(:overview_gen, gen)
      |> cancel_async(:fetch_chart_overview)
      |> start_async(:fetch_chart_overview, fn ->
        secop_obj
        |> Window.fetch_overview(plot, envelope: envelope, gen: gen)
        |> add_activity(plot, act_source, {nil, nil})
      end)

    {:noreply, socket}
  end

  def handle_event("fetch-chart-overview", _params, socket), do: {:noreply, socket}

  # The activity strip of a window whose readings needed no load: its
  # activity was drawn from the aggregates and is wanted in detail.
  def handle_event(
        "fetch-activity-window",
        %{"from" => from_ms, "to" => to_ms} = params,
        %{assigns: %{plot: %AsyncResult{ok?: true, result: %{option: %{_activity: _}} = plot}}} =
          socket
      )
      when is_number(from_ms) and is_number(to_ms) and from_ms <= to_ms do
    act_source = socket.assigns.activity_source
    req = params["req"]
    {from_ms, to_ms} = Window.clamp_range(from_ms, to_ms)

    socket =
      socket
      |> cancel_async(:fetch_activity)
      |> start_async(:fetch_activity, fn ->
        plot |> Activity.reply(act_source, {trunc(from_ms), trunc(to_ms)}) |> Map.put(:req, req)
      end)

    {:noreply, socket}
  end

  def handle_event("fetch-activity-window", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("request-chart-data", %{"id" => chart_id}, %{assigns: assigns} = socket) do
    if String.ends_with?(chart_id, "-calib") do
      case async_result_value(assigns[:calibration_plot]) do
        %{option: option} ->
          {:noreply, push_event(socket, "echarts-data-#{chart_id}", %{option: option})}

        _ ->
          {:noreply, socket}
      end
    else
      case async_result_value(assigns[:plot]) do
        %{option: _option, _payload_stripped: true} ->
          {:noreply, reload_plot(socket)}

        %{option: option} ->
          {:noreply, push_event(socket, "echarts-data-#{socket.assigns.id}", %{option: option})}

        _ ->
          {:noreply, socket}
      end
    end
  end

  @impl true
  def handle_event("paginate", %{"offset" => offset}, socket) when is_binary(offset) do
    with %AsyncResult{ok?: true, result: %{meta: current_meta}} <- socket.assigns.table_data,
         {offset, ""} when offset >= 0 <- Integer.parse(offset) do
      params = Map.put(current_meta.params, :offset, offset)
      secop_obj = socket.assigns.parameter

      {:noreply, assign_async(socket, :table_data, fn -> get_tabledata(secop_obj, params) end)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("paginate", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("sort", %{"order" => field}, socket) when is_binary(field) do
    case socket.assigns.table_data do
      %AsyncResult{ok?: true, result: %{meta: current_meta}} ->
        ash_pagify = AshPagify.push_order(current_meta.ash_pagify, field)
        params = Map.put(current_meta.params, :order_by, ash_pagify.order_by)
        secop_obj = socket.assigns.parameter

        {:noreply, assign_async(socket, :table_data, fn -> get_tabledata(secop_obj, params) end)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("sort", _params, socket), do: {:noreply, socket}

  @impl true
  # no table for a module without a `value`, which a role plot can still draw
  def handle_event("set-display-mode", %{"mode" => "table"} = params, socket) do
    if tabular?(socket.assigns.secop_obj),
      do: set_display_mode(params["mode"], socket),
      else: {:noreply, socket}
  end

  def handle_event("set-display-mode", %{"mode" => mode}, socket)
      when mode in ["graph", "calibration"],
      do: set_display_mode(mode, socket)

  def handle_event("set-display-mode", _params, socket), do: {:noreply, socket}

  def handle_event("set-data-source", %{"source" => source}, socket)
      when source in ["acquisition", "value"] do
    if socket.assigns.acquisition_eligible? do
      new_source = String.to_existing_atom(source)

      if new_source == socket.assigns.data_source and
           socket.assigns.user_chose_source == new_source do
        {:noreply, socket}
      else
        socket =
          socket
          |> cancel_async(:fetch_chart_range)
          |> cancel_async(:fetch_chart_window)
          |> cancel_async(:fetch_chart_overview)
          |> cancel_async(:refresh_acquisition)
          |> assign(:data_source, new_source)
          |> assign(:user_chose_source, new_source)
          |> assign(:acq_refreshing?, false)
          |> assign(:acq_refresh_pending?, false)
          |> assign(:live_range_from, nil)
          |> reload_plot()

        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set-data-source", _params, socket), do: {:noreply, socket}

  defp set_display_mode(mode, socket) do
    display_mode = String.to_existing_atom(mode)
    secop_obj = socket.assigns.secop_obj

    socket =
      case display_mode do
        # already shown: nothing to do (a live plot would lose its buffers),
        # unless it failed to load
        :graph
        when socket.assigns.display_mode == :graph and
               socket.assigns.plot.failed in [nil, false] ->
          socket

        # A live plot is loaded again: the readings it got while the table
        # was shown went into a chart that is gone.
        :graph when socket.assigns.plot == nil or socket.assigns.plot_mode == :live ->
          reload_plot(socket)

        :graph ->
          case socket.assigns.plot do
            %{ok?: true, result: %{option: _option, _payload_stripped: true}} ->
              reload_plot(socket)

            %{ok?: true, result: %{option: option}} ->
              push_event(socket, "echarts-data-#{socket.assigns.id}", %{option: option})

            _ ->
              socket
          end

        :table ->
          if socket.assigns.table_data == nil do
            socket |> assign_async(:table_data, fn -> get_tabledata(secop_obj) end)
          else
            socket
          end

        :calibration ->
          if socket.assigns.calibration_plot == nil do
            secop_obj = socket.assigns.secop_obj

            socket
            |> assign_async(:calibration_plot, fn ->
              {:ok, %{calibration_plot: PlotDB.calibration_plot(secop_obj)}}
            end)
          else
            socket
          end
      end

    {:noreply, assign(socket, :display_mode, display_mode)}
  end

  @impl true
  def handle_async(:load_plot, {:ok, {resolved_source, plot}}, socket) do
    socket = assign(socket, :data_source, resolved_source)
    handle_async(:load_plot, {:ok, plot}, socket)
  end

  # nothing to plot after all (a custom plot whose traces all dropped, on a
  # module whose value isn't plottable): its table, not an empty chart
  def handle_async(:load_plot, {:ok, %{plottable: false} = plot}, socket) do
    secop_obj = socket.assigns.secop_obj

    socket =
      socket
      |> assign(:plot, AsyncResult.ok(socket.assigns.plot, plot))
      |> assign(:rebuilding_plot, false)

    socket =
      if socket.assigns.display_mode == :graph and tabular?(secop_obj) do
        socket
        |> assign(:display_mode, :table)
        |> assign(:plottable, false)
        |> assign_async(:table_data, fn -> get_tabledata(secop_obj) end)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_async(:load_plot, {:ok, plot}, socket) do
    height = chart_height(plot, socket.assigns.base_height)

    plot =
      plot
      |> StructDType.fit_height(height)
      |> TimePlot.fit_height(height)

    push? =
      socket.assigns.display_mode == :graph and Map.get(plot, :plottable) and
        Map.get(plot, :option) != nil

    stored_plot = if push?, do: Window.strip_payload(plot), else: plot
    socket = seed_activity(socket, plot)

    socket =
      socket
      |> assign(:plot, AsyncResult.ok(socket.assigns.plot, stored_plot))
      |> assign(:chart_height, height)
      |> assign(:rebuilding_plot, false)
      |> maybe_init_live_range(plot)

    socket =
      if push? do
        push_event(socket, "echarts-data-#{socket.assigns.id}", %{
          option: plot.option
        })
      else
        socket
      end

    socket = push_gap_events(socket, stored_plot)
    socket = push_activity_events(socket, stored_plot)

    socket =
      if socket.assigns.acq_refresh_pending? and socket.assigns.data_source == :acquisition and
           socket.assigns.plot_mode == :live and socket.assigns.display_mode == :graph do
        start_acquisition_refresh(socket)
      else
        assign(socket, :acq_refresh_pending?, false)
      end

    {:noreply, socket}
  end

  def handle_async(:load_plot, {:exit, reason}, socket) do
    socket = assign(socket, :rebuilding_plot, false)
    {:noreply, assign(socket, :plot, AsyncResult.failed(socket.assigns.plot, {:exit, reason}))}
  end

  def handle_async(:refresh_acquisition, {:ok, payload}, socket) do
    socket = assign(socket, :acq_refreshing?, false)

    socket =
      if socket.assigns.display_mode == :graph and socket.assigns.data_source == :acquisition do
        socket = push_event(socket, "replace-chart-data-#{socket.assigns.id}", payload)

        if socket.assigns.acq_refresh_pending?,
          do: start_acquisition_refresh(socket),
          else: socket
      else
        assign(socket, :acq_refresh_pending?, false)
      end

    {:noreply, socket}
  end

  def handle_async(:refresh_acquisition, {:exit, {:shutdown, :cancel}}, socket) do
    {:noreply, assign(socket, acq_refreshing?: false, acq_refresh_pending?: false)}
  end

  def handle_async(:refresh_acquisition, {:exit, reason}, socket) do
    Logger.warning("Refreshing live acquisition plot failed: #{inspect(reason)}")
    {:noreply, assign(socket, acq_refreshing?: false, acq_refresh_pending?: false)}
  end

  def handle_async(:fetch_activity, {:ok, %{activity: _} = reply}, socket),
    do: {:noreply, push_event(socket, "activity-window-#{socket.assigns.id}", reply)}

  def handle_async(:fetch_activity, {:ok, _reply}, socket), do: {:noreply, socket}

  def handle_async(:fetch_activity, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:fetch_activity, {:exit, reason}, socket) do
    Logger.error("Activity window fetch failed: #{inspect(reason)}")
    {:noreply, socket}
  end

  def handle_async(:array_reading, {:ok, nil}, socket), do: {:noreply, socket}

  def handle_async(:array_reading, {:ok, snapshot}, socket) do
    {:noreply, push_event(socket, "array-reading-#{socket.assigns.id}", snapshot)}
  end

  def handle_async(:array_reading, {:exit, reason}, socket) do
    Logger.warning("Loading array reading failed: #{inspect(reason)}")
    {:noreply, socket}
  end

  def handle_async(:fetch_chart_range, {:ok, {:rebuild, param}}, socket) do
    {:noreply, rebuild_as_latest(socket, param, fn -> ArrayLatest.fetch_latest(param) end)}
  end

  def handle_async(:fetch_chart_range, {:ok, update_data}, socket) do
    {:noreply, push_event(socket, "prepend-chart-data-#{socket.assigns.id}", update_data)}
  end

  # cancelled by rebuild_as_latest/3
  def handle_async(:fetch_chart_range, {:exit, {:shutdown, :cancel}}, socket),
    do: {:noreply, socket}

  def handle_async(:fetch_chart_range, {:exit, reason}, socket) do
    Logger.error("Chart range fetch failed: #{inspect(reason)}")

    {:noreply,
     push_event(socket, "range-chart-error-#{socket.assigns.id}", %{
       req: socket.assigns[:range_req]
     })}
  end

  def handle_async(:fetch_chart_window, {:ok, {:rebuild, param}}, socket) do
    {:noreply, rebuild_as_latest(socket, param, fn -> ArrayLatest.fetch_latest(param) end)}
  end

  def handle_async(:fetch_chart_window, {:ok, window}, socket) do
    {:noreply, push_event(socket, "window-chart-data-#{socket.assigns.id}", window)}
  end

  # replaced by a newer window, or by rebuild_as_latest/3
  def handle_async(:fetch_chart_window, {:exit, {:shutdown, :cancel}}, socket),
    do: {:noreply, socket}

  def handle_async(:fetch_chart_window, {:exit, reason}, socket) do
    Logger.error("Chart window fetch failed: #{inspect(reason)}")

    {:noreply,
     push_event(socket, "window-chart-error-#{socket.assigns.id}", %{
       req: socket.assigns[:window_req]
     })}
  end

  def handle_async(:fetch_chart_overview, {:ok, {:rebuild, param}}, socket) do
    {:noreply, rebuild_as_latest(socket, param, fn -> ArrayLatest.fetch_latest(param) end)}
  end

  def handle_async(:fetch_chart_overview, {:ok, overview}, socket) do
    {:noreply, push_event(socket, "overview-chart-data-#{socket.assigns.id}", overview)}
  end

  # replaced by a newer reload, or by rebuild_as_latest/3
  def handle_async(:fetch_chart_overview, {:exit, {:shutdown, :cancel}}, socket),
    do: {:noreply, socket}

  # the hook goes back to the mode it has loaded
  def handle_async(:fetch_chart_overview, {:exit, reason}, socket) do
    Logger.error("Chart overview reload failed: #{inspect(reason)}")

    {:noreply,
     push_event(socket, "overview-chart-error-#{socket.assigns.id}", %{
       gen: socket.assigns[:overview_gen]
     })}
  end

  def handle_async(:reload_calibration_plot, {:ok, calib}, socket) do
    socket =
      assign(socket, :calibration_plot, AsyncResult.ok(socket.assigns.calibration_plot, calib))

    socket =
      if socket.assigns.display_mode == :calibration and Map.get(calib, :plot_available) do
        push_event(socket, "echarts-data-#{socket.assigns.id}-calib", %{option: calib.option})
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_async(:reload_calibration_plot, {:exit, reason}, socket) do
    {:noreply,
     assign(
       socket,
       :calibration_plot,
       AsyncResult.failed(socket.assigns.calibration_plot, {:exit, reason})
     )}
  end

  defp latest_reading_plot?(%AsyncResult{ok?: true, result: %{plot_type: :array_latest}}),
    do: true

  defp latest_reading_plot?(_plot), do: false

  defp utc_ms(%DateTime{} = ts), do: DateTime.to_unix(ts, :millisecond)

  defp utc_ms(%NaiveDateTime{} = ts),
    do: ts |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:millisecond)

  defp micros(%{microsecond: {us, _precision}}), do: us

  defp tab_class(true),
    do: "bg-base-100 text-base-content font-semibold shadow-[var(--sc-shadow-card)]"

  defp tab_class(false), do: "text-muted hover:text-base-content hover:bg-base-100/60"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={"history-#{@id}"} class={["flex min-w-0 flex-1 flex-col", assigns[:class]]}>
      <div :if={@display_mode != :empty} class="mb-1.5 flex flex-wrap items-center gap-1">
        <div
          role="tablist"
          aria-label="View"
          class="sc-well flex items-center gap-0.5 rounded-field border p-0.5"
        >
          <button
            :for={
              {mode, label, shown} <- [
                {:graph, "Graph", @plottable},
                {:table, "Table", tabular?(@secop_obj)},
                {:calibration, "Calibration", @interface_class == "calibratable"}
              ]
            }
            :if={shown}
            id={"#{@id}-tab-#{mode}"}
            type="button"
            role="tab"
            aria-selected={to_string(@display_mode == mode)}
            class={[
              "cursor-pointer rounded-[5px] px-2 py-0.5 text-[11px] transition-all",
              tab_class(@display_mode == mode)
            ]}
            phx-click={JS.push("set-display-mode", value: %{mode: mode}, target: @myself)}
          >
            {label}
          </button>
        </div>
        <%!-- Acquisition / Value source switch for eligible acquisition channels --%>
        <div
          :if={@display_mode == :graph and @acquisition_eligible?}
          id={"data-source-#{@id}"}
          role="group"
          aria-label="Data source"
          class="sc-well ml-1 flex items-center gap-0.5 rounded-field border p-0.5"
        >
          <button
            :for={{source, label, tip} <- SecantServiceWeb.Components.XYPlot.data_sources()}
            id={"#{@id}-source-#{source}"}
            title={tip}
            type="button"
            aria-pressed={to_string(@data_source == source)}
            class={[
              "rounded px-1.5 py-0.5 text-[11px] transition-colors",
              tab_class(@data_source == source)
            ]}
            phx-click={JS.push("set-data-source", value: %{source: source}, target: @myself)}
          >
            {label}
          </button>
        </div>
        <%!-- Heatmap / Lines switch, filled by the chart hook for array plots --%>
        <div
          :if={@display_mode == :graph}
          id={"array-mode-#{@id}"}
          phx-update="ignore"
          role="group"
          aria-label="Array plot style"
          class="ml-2 flex rounded border border-line p-0.5 empty:hidden"
        >
        </div>
        <%!-- min/mean/max envelope on or off, filled by the chart hook for historical line plots --%>
        <div
          :if={@display_mode == :graph}
          id={"envelope-toggle-#{@id}"}
          phx-update="ignore"
          class="flex empty:hidden"
        >
        </div>
        <.offline_mark :if={@offline} offline={@offline} class="ml-2" />
        <span class="flex-1"></span>
        <%!-- "min/max per 15 min" or "every reading", filled by the chart hook --%>
        <span
          :if={@display_mode == :graph}
          id={"resolution-#{@id}"}
          phx-update="ignore"
          class="mr-1 font-mono text-[11px] text-muted empty:hidden"
        ></span>
        <div
          :if={@display_mode == :graph}
          id={"range-buttons-#{@id}"}
          phx-update="ignore"
          class="flex gap-0.5"
        >
        </div>
        <a
          :if={@parameter}
          id={"csv-export-#{@id}"}
          href={~p"/export/parameter/#{@parameter.id}"}
          download
          class="inline-flex items-center gap-1 rounded-field border border-line bg-base-100 px-1.5 py-0.5 text-[11px] font-medium text-muted transition-colors hover:border-[var(--sc-line-strong)] hover:text-base-content"
          title={"Download all recorded values of #{@parameter.name} as CSV"}
        >
          <.icon name="hero-arrow-down-tray-micro" class="size-3.5" /> CSV
        </a>
        <%!-- a long array's latest reading is drawn over its index, not time --%>
        <button
          :if={@range_slider and @display_mode == :graph and not latest_reading_plot?(@plot)}
          id={"rangeslider-btn-#{@id}"}
          type="button"
          class="cursor-pointer rounded-field border border-line bg-base-100 px-1.5 py-0.5 text-[11px] text-muted transition-colors hover:border-[var(--sc-line-strong)] hover:text-base-content aria-pressed:border-primary/50 aria-pressed:bg-primary/12 aria-pressed:text-ink"
          data-chart-id={@id}
          title="Show or hide the time range slider"
          aria-label="Time range slider"
          aria-pressed="false"
          phx-click={
            JS.toggle_attribute({"aria-pressed", "true", "false"})
            |> JS.dispatch("toggle-rangeslider")
          }
        >
          <.icon name="hero-arrows-right-left-micro" class="size-3.5" />
        </button>
      </div>

      <%= case @display_mode do %>
        <% :graph -> %>
          <%= if @plottable do %>
            <.async_result :let={_plot} assign={@plot}>
              <:loading>
                <div
                  class="flex animate-pulse items-center justify-center rounded-box bg-base-200 text-muted"
                  style={"height: calc(#{@chart_height}px * var(--plot-grow, 1))"}
                >
                  Loading plot…
                </div>
              </:loading>
              <:failed>
                <div class="rounded-box border border-st-error/50 p-3 text-st-error">
                  Could not load the plot.
                </div>
              </:failed>

              <div
                class="rounded-box border border-line bg-base-100 p-1"
                style={"height: calc(#{@chart_height}px * var(--plot-grow, 1))"}
              >
                <div id={@id} class="h-full" phx-hook="EChartsChart" phx-update="ignore"></div>
              </div>
              <%!-- time slider of long-array plots, filled by the chart hook --%>
              <div
                id={"array-scrub-#{@id}"}
                phx-update="ignore"
                class="mt-1.5 flex items-center gap-2 empty:hidden"
              >
              </div>
            </.async_result>
          <% else %>
            <div class="flex h-24 items-center justify-center rounded-box border border-dashed border-line text-muted">
              Data not plottable
            </div>
          <% end %>
        <% :table -> %>
          <.async_result :let={table_data} assign={@table_data}>
            <:loading>
              <div class="h-40 animate-pulse rounded-box bg-base-200"></div>
            </:loading>
            <:failed>
              <div class="rounded-box border border-st-error/50 p-3 text-st-error">
                Could not load the values.
              </div>
            </:failed>
            <div
              id={"#{@id}-table-wrap"}
              phx-hook=".LocalTimes"
              class="overflow-x-auto rounded-box border border-line text-xs"
            >
              <AshPagify.Components.table
                items={table_data.parameter_values}
                meta={table_data.meta}
                on_sort={JS.push("sort", target: @myself)}
                opts={table_opts()}
                id={"#{@id}-table"}
              >
                <:col :let={parameter_value} label="Time" field={:timestamp}>
                  <%!-- UTC until the hook shows it in the browser's time zone, like the charts --%>
                  <span
                    class="font-mono"
                    data-utc-ms={utc_ms(parameter_value.timestamp)}
                    data-us={micros(parameter_value.timestamp)}
                  >
                    {Calendar.strftime(parameter_value.timestamp, "%d.%m.%Y %H:%M:%S.%f")} UTC
                  </span>
                </:col>
                <:col :let={parameter_value} label="Value" field={Storage.column(@parameter)}>
                  <div class="max-w-[24rem] truncate font-mono">
                    {Storage.display_value(parameter_value, @parameter)}
                  </div>
                </:col>
              </AshPagify.Components.table>

              <AshPagify.Components.pagination
                meta={table_data.meta}
                on_paginate={JS.push("paginate", target: @myself)}
                opts={history_pagination_opts()}
              />
              <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTimes">
                // Reading times in the browser's time zone, as the charts show
                // them: dd.mm.yyyy hh:mm:ss.ffffff.
                const pad = (n, w = 2) => String(n).padStart(w, "0");
                const zoneFormat = new Intl.DateTimeFormat(undefined, { timeZoneName: "short" });
                const zone = (d) =>
                  zoneFormat.formatToParts(d).find((p) => p.type === "timeZoneName")?.value ?? "";
                const show = (root) => {
                  root.querySelectorAll("[data-utc-ms]").forEach((el) => {
                    const d = new Date(Number(el.dataset.utcMs));
                    if (isNaN(d)) return;
                    el.textContent =
                      `${pad(d.getDate())}.${pad(d.getMonth() + 1)}.${d.getFullYear()} ` +
                      `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}.${pad(el.dataset.us, 6)} ${zone(d)}`;
                  });
                };
                export default {
                  mounted() { show(this.el); },
                  updated() { show(this.el); },
                };
              </script>
            </div>
          </.async_result>
        <% :calibration -> %>
          <.async_result :let={_calib} assign={@calibration_plot}>
            <:loading>
              <div class="flex h-[520px] animate-pulse items-center justify-center rounded-box bg-base-200 text-muted">
                Computing calibration curves...
              </div>
            </:loading>
            <:failed>
              <div class="rounded-box border border-st-error/50 p-3 text-st-error">
                Could not compute the calibration curves.
              </div>
            </:failed>
            <div class="rounded-box border border-line bg-base-100 p-1">
              <div id={"#{@id}-calib"} class="h-[640px]" phx-hook="EChartsChart" phx-update="ignore">
              </div>
            </div>
          </.async_result>
        <% :empty -> %>
          <%!-- nothing to show, e.g. communicator modules without a value --%>
        <% _ -> %>
          <div class="rounded-box border border-dashed border-line p-4 text-muted">
            Unknown display mode
          </div>
      <% end %>
    </div>
    """
  end

  defp reload_plot(socket) do
    secop_obj = socket.assigns.secop_obj
    plot_mode = socket.assigns.plot_mode
    plot_spec = socket.assigns.plot_spec
    acq_source = socket.assigns.acquisition_source
    acq_eligible? = socket.assigns.acquisition_eligible?
    chosen = socket.assigns.user_chose_source
    act_source = socket.assigns.activity_source

    socket
    |> assign(:plot, AsyncResult.loading())
    |> cancel_async(:fetch_chart_range)
    |> cancel_async(:refresh_acquisition)
    |> assign(:acq_refreshing?, false)
    |> assign(:acq_refresh_pending?, false)
    |> start_async(:load_plot, fn ->
      secop_obj
      |> init_plot(plot_mode, plot_spec, acq_source, acq_eligible?, chosen)
      |> with_activity(act_source, plot_mode)
    end)
  end

  defp acquisition_eligible?(%{mode: :incremental}, _plot_mode, nil), do: true
  defp acquisition_eligible?(%{mode: :end_of_cycle}, :historical, nil), do: true
  defp acquisition_eligible?(_source, _plot_mode, _plot_spec), do: false

  defp init_plot(secop_obj, plot_mode, plot_spec, acq_source, true = _eligible?, chosen) do
    use_acq? =
      case chosen do
        :acquisition -> true
        :value -> false
        nil -> AcquisitionData.has_data?(acq_source)
      end

    if use_acq?,
      do: {:acquisition, PlotDB.init_acquisition(acq_source, plot_mode)},
      else: {:value, PlotDB.init(secop_obj, plot_mode, plot_spec)}
  end

  defp init_plot(secop_obj, plot_mode, plot_spec, _acq_source, false, _chosen) do
    {:value, PlotDB.init(secop_obj, plot_mode, plot_spec)}
  end

  defp start_acquisition_refresh(socket) do
    source = socket.assigns.acquisition_source
    from_ms = socket.assigns.live_range_from
    act_source = socket.assigns.activity_source
    plot = async_result_value(socket.assigns.plot)

    socket
    |> assign(:acq_refreshing?, true)
    |> assign(:acq_refresh_pending?, false)
    |> start_async(:refresh_acquisition, fn ->
      source
      |> Window.fetch_acquisition_replace(from_ms, nil)
      |> add_activity(plot, act_source, {from_ms, nil})
    end)
  end

  defp maybe_init_live_range(
         %{assigns: %{plot_mode: :live}} = socket,
         %{plot_type: :acquisition, option: %{xAxis: %{min: min}}}
       ) do
    assign(socket, :live_range_from, min)
  end

  defp maybe_init_live_range(socket, _plot), do: socket

  defp maybe_widen_live_range(socket, %{plot_type: :acquisition}, nil),
    do: assign(socket, :live_range_from, nil)

  defp maybe_widen_live_range(socket, %{plot_type: :acquisition}, from_ms)
       when is_number(from_ms) do
    current = socket.assigns.live_range_from

    next =
      case current do
        nil -> nil
        cur -> min(cur, trunc(from_ms))
      end

    assign(socket, :live_range_from, next)
  end

  defp maybe_widen_live_range(socket, _plot, _from_ms), do: socket

  defp envelope_flag(%{"envelope" => true}), do: true
  defp envelope_flag(_params), do: false

  defp gen(%{"gen" => gen}) when is_integer(gen), do: gen
  defp gen(_params), do: nil

  defp push_gap_events(socket, %{option: %{_gaps: _}}) do
    socket.assigns.gap_events
    |> Enum.reduce(socket, &push_event(&2, "gap-chart-#{socket.assigns.id}", &1))
    |> assign(:gap_events, [])
  end

  defp push_gap_events(socket, _plot), do: assign(socket, :gap_events, [])

  # -- the activity strip (SecantService.PlotDB.Activity) ------------------------

  defp with_activity(loaded, nil, _plot_mode), do: loaded

  defp with_activity({source, plot}, act_source, plot_mode),
    do: {source, Activity.put(plot, act_source, Activity.load_window(plot_mode))}

  defp add_activity(%{} = reply, %{} = plot, act_source, window),
    do: Map.merge(reply, Activity.reply(plot, act_source, window))

  defp add_activity(reply, _plot, _act_source, _window), do: reply

  # the state in force at the end of a load: its last entry, if open
  defp seed_activity(socket, %{option: %{_activity: %{entries: entries}}}) do
    state =
      case List.last(entries) do
        [t0, nil, s, _] when s in ["acq", "held", "idle"] ->
          %{state: String.to_existing_atom(s), since: t0}

        _ ->
          Activity.unknown()
      end

    assign(socket, :activity_state, state)
  end

  defp seed_activity(socket, _plot), do: assign(socket, :activity_state, Activity.unknown())

  # Status reports and recording stops for the strip, in arrival order:
  # applied once the plot has loaded, queued while it loads.
  defp activity_event(socket, event) do
    cond do
      socket.assigns[:plot_mode] != :live or not socket.assigns[:plottable] ->
        socket

      socket.assigns.plot.loading || socket.assigns[:rebuilding_plot] ->
        update(socket, :activity_events, &(&1 ++ [event]))

      not socket.assigns.plot.ok? ->
        socket

      match?(%{option: %{_activity: _}}, socket.assigns.plot.result) ->
        apply_activity(socket, event)

      true ->
        socket
    end
  end

  defp push_activity_events(socket, %{option: %{_activity: _}}) do
    socket.assigns.activity_events
    |> Enum.reduce(assign(socket, :activity_events, []), &apply_activity(&2, &1))
  end

  defp push_activity_events(socket, _plot), do: assign(socket, :activity_events, [])

  defp apply_activity(socket, event) do
    old = socket.assigns.activity_state

    {new, closed} =
      case event do
        {:status, reading} -> Activity.step(old, reading)
        {:stopped, ms} -> Activity.stop(old, ms)
      end

    socket = assign(socket, :activity_state, new)

    if new == old do
      socket
    else
      push_event(socket, "activity-chart-#{socket.assigns.id}", %{
        closed: closed,
        open: Activity.open_entry(new)
      })
    end
  end

  # After a reconnect the node sends its values again, with the times they
  # last changed: a status from before recording stopped holds from when it
  # came, not from before the gap.
  defp after_stop({ms, code, text}, stopped_at) when is_integer(stopped_at) and ms < stopped_at,
    do: {System.os_time(:millisecond), code, text}

  defp after_stop(reading, _stopped_at), do: reading

  # a status report `[[code, text | _], qualifiers]` as `{ms, code, text}`
  defp status_reading([[code, text | _], qualifiers]),
    do: {DateTime.to_unix(AcqCommon.at(qualifiers), :millisecond), code, text}

  defp status_reading([[code], qualifiers]), do: status_reading([[code, nil], qualifiers])
  defp status_reading(_report), do: nil
end
