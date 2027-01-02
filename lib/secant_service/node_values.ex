defmodule SecantService.NodeValues do
  @moduledoc """
  The current value of every parameter of one node, processed for display.

  Changed values are not broadcast one by one. They are collected, the
  current value per parameter (its latest reading and, if one came after it,
  the latest error), and published together once per `:values_publish_interval`
  (250 ms by default) as
  `{:value_updates, {node_id, uuid}, %{{module, parameter} => processed}}` on
  `SecantService.Topics.processed_values/1`. Every dashboard viewer of the
  node then handles a few messages per second instead of one per update.

  The values known at the start are published too: a page that stayed open while
  the services of its node were down has missed what came in between.

  The values are kept in one place, an ETS table of this process with the key
  `{module, parameter}`. It is the value of the process's entry in
  `Registry.NodeValues`, so `get_value/3` reads it without asking the process.
  """
  use GenServer
  alias SecantService.ClientNode
  alias SecantService.Topics
  require Logger

  @pubsub_name :secant_client_pubsub
  @default_publish_interval 250
  @default_timestamp_publish_interval 900

  def start_link(node_db) do
    state = %{node_db: node_db}

    GenServer.start_link(__MODULE__, state,
      name: {:via, Registry, {Registry.NodeValues, node_db.node_id}}
    )
  end

  @doc """
  All values, `%{module => %{parameter => processed}}`, with every update that
  was sent to the process before this call.
  """
  def get_values(node_id), do: call(node_id, :get_values)

  def get_node_db(node_id), do: call(node_id, :get_node_db)

  @doc """
  Returns `{:ok, {node_db, values}}` read atomically from the same process, so the
  description and the values always belong to the same node services generation.
  """
  def get_snapshot(node_id), do: call(node_id, :get_snapshot)

  @doc """
  The current value of one parameter. Never waits for the process, so it can be
  used in a render; `{:error, :not_found}` while the node has no running services.
  """
  def get_value(node_id, module, parameter) do
    with [{_pid, table}] <- Registry.lookup(Registry.NodeValues, node_id),
         [{_key, value}] <- :ets.lookup(table, {module, parameter}) do
      {:ok, value}
    else
      [] -> {:error, :not_found}
    end
  rescue
    # the process is still starting (no table yet) or has just stopped
    ArgumentError -> {:error, :not_found}
  end

  # The services of a node are stopped and restarted whenever its description
  # changes, so the process may vanish between the lookup and the call. Treat
  # that like "not running" instead of crashing the caller.
  defp call(node_id, message) do
    case Registry.lookup(Registry.NodeValues, node_id) do
      [] ->
        Logger.debug("NodeValues process not found for node ID: #{inspect(node_id)}")
        {:error, :not_found}

      [{pid, _value}] ->
        try do
          {:ok, GenServer.call(pid, message)}
        catch
          :exit, reason ->
            Logger.debug("NodeValues for #{inspect(node_id)} unavailable: #{inspect(reason)}")
            {:error, :not_found}
        end
    end
  end

  @impl true
  def init(state) do
    Phoenix.PubSub.subscribe(@pubsub_name, Topics.value_update(state.node_db.node_id))
    Phoenix.PubSub.subscribe(@pubsub_name, Topics.error_update(state.node_db.node_id))
    # A check (or schemata) that finished before this subscription is not
    # in node_db; Model.set_current_node/2 reads it then.
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.secop_checks())
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.schemata())

    values = initial_values(state.node_db)
    table = :ets.new(:node_values, [:set, :protected])
    :ets.insert(table, Map.to_list(values))
    # only now, so that no reader sees a part of the values
    {_new, _old} =
      Registry.update_value(Registry.NodeValues, state.node_db.node_id, fn _ -> table end)

    pending = reported(values)
    log_missing(state.node_db, values, pending)
    now = System.monotonic_time(:millisecond)

    state =
      state
      |> Map.put(:table, table)
      |> Map.put(:pending, pending)
      |> Map.put(:last_published_at, Map.new(pending, fn {key, _} -> {key, now} end))

    if pending != %{}, do: Process.send_after(self(), :publish, publish_interval())

    Logger.debug(
      "Started NodeValues for Node: #{state.node_db.equipment_id} (#{state.node_db.uuid})"
    )

    {:ok, state}
  end

  defp reported(values),
    do: Map.filter(values, fn {_key, v} -> v[:data_report] || v[:error_report] end)

  # A node that could not be reached since the start of the service has no values
  # at all, which is no fault of the node: its session is kept until it is back.
  defp log_missing(node_db, _values, reported) when map_size(reported) == 0 do
    Logger.info("No values yet from #{node_db.host}:#{node_db.port}")
  end

  defp log_missing(node_db, values, reported) do
    missing =
      for {{module, parameter} = key, _processed} <- values,
          not is_map_key(reported, key),
          do: "#{module}:#{parameter}"

    if missing != [] do
      Logger.warning(
        "No value from #{node_db.host}:#{node_db.port} for #{missing |> Enum.sort() |> Enum.join(", ")}"
      )
    end
  end

  @impl true
  def handle_info({:value_update, module, accessible, data_report}, state) do
    {:noreply, apply_update(state, module, accessible, data_report)}
  end

  def handle_info({:error_update, module, accessible, error_report}, state) do
    {:noreply, apply_update(state, module, accessible, {:error_report, error_report})}
  end

  # The SECoP check runs in the background, after the node is stored
  def handle_info({:secop_check, uuid, check_result}, %{node_db: %{uuid: uuid}} = state) do
    {:noreply, put_in(state.node_db.check_result, check_result)}
  end

  def handle_info({:secop_check, _uuid, _check_result}, state), do: {:noreply, state}

  # Where the node's systems are defined is resolved in the background too
  def handle_info({:schemata, uuid, schemata}, %{node_db: %{uuid: uuid}} = state) do
    {:noreply, put_in(state.node_db.schemata, schemata)}
  end

  def handle_info({:schemata, _uuid, _schemata}, state), do: {:noreply, state}

  def handle_info(:publish, state) do
    %{node_id: node_id, uuid: uuid} = state.node_db

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.processed_values(node_id),
      {:value_updates, {node_id, uuid}, state.pending}
    )

    {:noreply, %{state | pending: %{}}}
  end

  # The topics carry more than this process acts on, and anything can be sent
  # to a registered process: an unknown message must not restart the node's
  # services.
  def handle_info(message, state) do
    Logger.debug("NodeValues: ignoring #{inspect(message, limit: 5)}")
    {:noreply, state}
  end

  defp apply_update(state, module, accessible, report) do
    key = {module, accessible}

    case store_report(state.table, key, report) do
      {:updated, processed} ->
        enqueue_pending(state, key, processed)

      {:timestamp_only, processed} ->
        if should_publish_timestamp?(state, key) do
          enqueue_pending(state, key, processed)
        else
          state
        end

      :unchanged ->
        state
    end
  end

  defp enqueue_pending(state, key, processed) do
    if map_size(state.pending) == 0,
      do: Process.send_after(self(), :publish, publish_interval())

    last_published_at =
      if Map.has_key?(state.pending, key) do
        state.last_published_at
      else
        Map.put(state.last_published_at, key, System.monotonic_time(:millisecond))
      end

    %{
      state
      | pending: Map.put(state.pending, key, processed),
        last_published_at: last_published_at
    }
  end

  defp should_publish_timestamp?(state, key) do
    if Map.has_key?(state.pending, key) do
      true
    else
      case Map.get(state.last_published_at, key) do
        nil -> true
        last -> System.monotonic_time(:millisecond) - last >= timestamp_publish_interval()
      end
    end
  end

  defp publish_interval,
    do: Application.get_env(:secant_service, :values_publish_interval, @default_publish_interval)

  defp timestamp_publish_interval,
    do:
      Application.get_env(
        :secant_service,
        :values_timestamp_publish_interval,
        @default_timestamp_publish_interval
      )

  @impl true
  def handle_call(:get_values, _from, state) do
    {:reply, all_values(state), state}
  end

  @impl true
  def handle_call(:get_node_db, _from, state) do
    {:reply, state.node_db, state}
  end

  def handle_call(:get_snapshot, _from, state) do
    {:reply, {state.node_db, all_values(state)}, state}
  end

  defp all_values(%{node_db: node_db, table: table}) do
    Map.new(node_db.modules, fn module ->
      {module.name,
       Map.new(module.parameters, fn parameter ->
         {parameter.name, :ets.lookup_element(table, {module.name, parameter.name}, 2)}
       end)}
    end)
  end

  defp initial_values(node_db) do
    now_ms = System.system_time(:millisecond)

    for module <- node_db.modules, parameter <- module.parameters, into: %{} do
      report = ClientNode.last_report(node_db.node_id, module.name, parameter.name)

      processed =
        process_data_report(parameter.name, report, parameter.datainfo)
        |> Map.put(:datainfo, parameter.datainfo)
        |> maybe_put_received_at(report, now_ms)

      {{module.name, parameter.name}, processed}
    end
  end

  defp maybe_put_received_at(param_val, nil, _now_ms), do: param_val

  defp maybe_put_received_at(param_val, _report, now_ms),
    do: Map.put(param_val, :received_at, now_ms)

  defp store_report(table, {module, accessible} = key, report) do
    case :ets.lookup(table, key) do
      [] ->
        Logger.warning("Parameter #{accessible} in module #{module} not found in values")
        :unchanged

      [{_key, old_param_val}] ->
        new_param_val =
          process_data_report(accessible, report, old_param_val.datainfo)
          |> maybe_put_received_at(report, System.system_time(:millisecond))

        # Merge the old parameter value with the new one
        merged_param_val = Map.merge(old_param_val, new_param_val)

        # if incoming update is a data_report, remove any existing error_report
        merged_param_val =
          if Map.has_key?(new_param_val, :data_report) do
            Map.drop(merged_param_val, [:error_report])
          else
            merged_param_val
          end

        # Compare without timestamps or server receive time
        old_without_timestamp = remove_timestamp(old_param_val)
        merged_without_timestamp = remove_timestamp(merged_param_val)
        old_t = report_t(old_param_val)
        new_t = report_t(merged_param_val)

        cond do
          old_without_timestamp != merged_without_timestamp ->
            :ets.insert(table, {key, merged_param_val})
            {:updated, merged_param_val}

          new_t != nil and new_t == old_t ->
            :unchanged

          true ->
            :ets.insert(table, {key, merged_param_val})
            {:timestamp_only, merged_param_val}
        end
    end
  end

  # Compare substantive value/error/non-t qualifiers by ignoring t and received_at.
  defp remove_timestamp(param_val) do
    param_val
    |> Map.delete(:received_at)
    |> Map.replace_lazy(:data_report, &without_t/1)
    |> Map.replace_lazy(:error_report, &without_t/1)
  end

  # [value, qualifiers] and [class, text, qualifiers]
  defp without_t([value, %{} = qualifiers]), do: [value, drop_t(qualifiers)]
  defp without_t([cls, text, %{} = qualifiers]), do: [cls, text, drop_t(qualifiers)]
  defp without_t(report), do: report

  defp drop_t(qualifiers), do: Map.drop(qualifiers, [:t, "t"])

  defp report_t(%{error_report: [_cls, _msg, %{} = qualifiers]}),
    do: Map.get(qualifiers, :t, Map.get(qualifiers, "t"))

  defp report_t(%{error_report: _}), do: nil

  defp report_t(%{data_report: [_value, %{} = qualifiers]}),
    do: Map.get(qualifiers, :t, Map.get(qualifiers, "t"))

  defp report_t(_), do: nil

  # Error reports come first: they can arrive for any accessible, including
  # "status", whose clause below expects a [value, qualifiers] data report.
  def process_data_report(_accessible, {:error_report, [_cls, _msg | _] = report}, datainfo) do
    %{error_report: report, datainfo: datainfo}
  end

  # no status received yet
  def process_data_report("status", nil, datainfo) do
    %{data_report: nil, datainfo: datainfo}
  end

  def process_data_report("status", [[stat_code, stat_string] | _] = data_report, datainfo)
      when is_integer(stat_code) and is_binary(stat_string) do
    %{
      data_report: data_report,
      stat_string: stat_string,
      stat_code: stat_code_name(stat_code, datainfo),
      stat_color: stat_code_to_color(stat_code),
      datainfo: datainfo
    }
  end

  # Not a [code, text] status (null, a bare number, a tuple that is too
  # short...). The report is kept as the node sent it and the status reads as
  # unknown: a node that sends this must not take its services down, and the
  # status before it no longer holds.
  def process_data_report("status", data_report, datainfo) do
    %{
      data_report: data_report,
      stat_string: "",
      stat_code: :unknown,
      stat_color: :unknown,
      datainfo: datainfo
    }
  end

  def process_data_report(nil, nil, nil) do
    nil
  end

  def process_data_report(_accessible, data_report, datainfo) do
    %{data_report: data_report, datainfo: datainfo}
  end

  # The name of `stat_code` in the enum of the status datainfo, `:unknown`
  # when the datainfo is not the tuple with an enum that it should be.
  def stat_code_lookup(stat_code, %{"members" => members}) when is_list(members) do
    with %{"members" => %{} = codes} <- Enum.find(members, &match?(%{"type" => "enum"}, &1)),
         {name, _value} <- Enum.find(codes, fn {_name, value} -> value == stat_code end) do
      name
    else
      _ -> :unknown
    end
  end

  def stat_code_lookup(_stat_code, _status_datainfo), do: :unknown

  @doc """
  The name to show for `stat_code`: its name in the status enum, or, for a
  code the enum does not list (e.g. a sub-state like 301), the name of its
  SECoP range with the number, like "BUSY 301"; outside the ranges the number.
  """
  def stat_code_name(stat_code, datainfo) do
    case stat_code_lookup(stat_code, datainfo) do
      :unknown -> range_name(stat_code)
      name -> name
    end
  end

  @range_names %{0 => "DISABLED", 1 => "IDLE", 2 => "WARN", 3 => "BUSY", 4 => "ERROR"}

  defp range_name(code) when code in 0..499, do: "#{@range_names[div(code, 100)]} #{code}"
  defp range_name(code), do: to_string(code)

  def stat_code_to_color(stat_code) do
    cond do
      # Disabled
      0 <= stat_code and stat_code < 100 -> :disabled
      # IDLE
      100 <= stat_code and stat_code < 200 -> :idle
      # WARNING
      200 <= stat_code and stat_code < 300 -> :warning
      # BUSY
      300 <= stat_code and stat_code < 400 -> :busy
      # ERROR
      400 <= stat_code and stat_code < 500 -> :error
      true -> :unknown
    end
  end
end
