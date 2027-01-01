defmodule SecantService.NodeValues do
  @moduledoc """
  The current value of every parameter of one node, processed for display.

  Changed values are not broadcast one by one. They are collected, the
  current value per parameter (its latest reading and, if one came after it,
  the latest error), and published together once per `:values_publish_interval`
  (250 ms by default) as
  `{:value_updates, node_id, %{{module, parameter} => processed}}` on
  `SecantService.Topics.processed_values/1`. Every dashboard viewer of the
  node then handles a few messages per second instead of one per update.

  The values known at the start are published too: a page that stayed open while
  the services of its node were down has missed what came in between.
  """
  use GenServer
  alias SecantClient.NodeTable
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

  def get_values(node_id), do: call(node_id, :get_values)

  def get_node_db(node_id), do: call(node_id, :get_node_db)

  @doc """
  Returns `{:ok, {node_db, values}}` read atomically from the same process, so the
  description and the values always belong to the same node services generation.
  """
  def get_snapshot(node_id), do: call(node_id, :get_snapshot)

  def get_value(node_id, module, parameter) do
    case lookup_service_ets(node_id, module, parameter) do
      {:ok, value} ->
        {:ok, value}

      :fallback ->
        case get_values(node_id) do
          {:ok, values} ->
            case get_in(values, [module, parameter]) do
              nil -> {:error, :not_found}
              value -> {:ok, value}
            end

          error ->
            error
        end
    end
  end

  defp lookup_service_ets(node_id, module, parameter)
       when is_binary(module) and is_binary(parameter) do
    case Registry.lookup(Registry.NodeValues, node_id) do
      [{_pid, _}] ->
        mod_atom = String.to_existing_atom(module)
        param_atom = String.to_existing_atom(parameter)

        case NodeTable.lookup({:service, node_id}, {:data_report, mod_atom, param_atom}) do
          {:ok, value} -> {:ok, value}
          _ -> :fallback
        end

      [] ->
        :fallback
    end
  rescue
    ArgumentError -> :fallback
  end

  defp lookup_service_ets(_node_id, _module, _parameter), do: :fallback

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

    # Remove any stale NodeTable entry before starting, so we always get a fresh table
    :ets.delete(:node_table_lookup, {:service, state.node_db.node_id})
    {:ok, table} = NodeTable.start({:service, state.node_db.node_id})

    values = get_val_map(state.node_db, table)
    pending = reported(values)
    log_missing(state.node_db, values, pending)
    now = System.monotonic_time(:millisecond)

    state =
      state
      |> Map.put(:table, table)
      |> Map.put(:values, values)
      |> Map.put(:pending, pending)
      |> Map.put(:last_published_at, Map.new(pending, fn {key, _} -> {key, now} end))

    if pending != %{}, do: Process.send_after(self(), :publish, publish_interval())

    Logger.debug(
      "Started NodeValues for Node: #{state.node_db.equipment_id} (#{state.node_db.uuid})"
    )

    {:ok, state}
  end

  defp reported(values) do
    for {module, parameters} <- values,
        {parameter, processed} <- parameters,
        processed[:data_report] || processed[:error_report],
        into: %{},
        do: {{module, parameter}, processed}
  end

  # A node that could not be reached since the start of the service has no values
  # at all, which is no fault of the node: its session is kept until it is back.
  defp log_missing(node_db, _values, reported) when map_size(reported) == 0 do
    Logger.info("No values yet from #{node_db.host}:#{node_db.port}")
  end

  defp log_missing(node_db, values, reported) do
    missing =
      for {module, parameters} <- values,
          {parameter, _processed} <- parameters,
          not is_map_key(reported, {module, parameter}),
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
    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      Topics.processed_values(state.node_db.node_id),
      {:value_updates, state.node_db.node_id, state.pending}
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

    case value_update(state.values, state.table, module, accessible, report) do
      {:ok, :updated, values, processed} ->
        enqueue_pending(%{state | values: values}, key, processed)

      {:ok, :timestamp_only, values, processed} ->
        state = %{state | values: values}

        if should_publish_timestamp?(state, key) do
          enqueue_pending(state, key, processed)
        else
          state
        end

      _ ->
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
    {:reply, state.values, state}
  end

  @impl true
  def handle_call(:get_node_db, _from, state) do
    {:reply, state.node_db, state}
  end

  def handle_call(:get_snapshot, _from, state) do
    {:reply, {state.node_db, state.values}, state}
  end

  def get_val_map(db_node, service_table) do
    node_id = db_node.node_id
    now_ms = System.system_time(:millisecond)

    Enum.reduce(db_node.modules, %{}, fn module, mod_acc ->
      parameter_map =
        Enum.reduce(module.parameters, %{}, fn parameter, param_acc ->
          param_val =
            case NodeTable.lookup(
                   node_id,
                   {:data_report, String.to_existing_atom(module.name),
                    String.to_existing_atom(parameter.name)}
                 ) do
              {:ok, data_report} -> data_report
              {:error, _} -> nil
            end

          param_val =
            process_data_report(parameter.name, param_val, parameter.datainfo)
            |> Map.put(:datainfo, parameter.datainfo)
            |> maybe_put_received_at(param_val, now_ms)

          # write processed param val to service ets table
          insert_parameter_value(service_table, module.name, parameter.name, param_val)

          Map.put(param_acc, parameter.name, param_val)
        end)

      Map.put(mod_acc, module.name, parameter_map)
    end)
  end

  defp maybe_put_received_at(param_val, nil, _now_ms), do: param_val

  defp maybe_put_received_at(param_val, _report, now_ms),
    do: Map.put(param_val, :received_at, now_ms)

  def insert_parameter_value(table, module, accessible, param_val) do
    # write param val to service ets table
    key = {:data_report, String.to_existing_atom(module), String.to_existing_atom(accessible)}
    value = param_val
    true = :ets.insert(table, {key, value})

    {:ok}
  end

  def value_update(
        values,
        table,
        module,
        accessible,
        data_report,
        now_ms \\ System.system_time(:millisecond)
      ) do
    # Check if the module exists
    case get_in(values, [module, accessible]) do
      nil ->
        Logger.warning("Parameter #{accessible} in module #{module} not found in values")
        {:error, :parameter_not_found, values}

      old_param_val ->
        new_param_val =
          process_data_report(accessible, data_report, old_param_val.datainfo)
          |> maybe_put_received_at(data_report, now_ms)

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
            insert_parameter_value(table, module, accessible, merged_param_val)

            {:ok, :updated, put_in(values, [module, accessible], merged_param_val),
             merged_param_val}

          new_t != nil and new_t == old_t ->
            {:ok, :equal, values}

          true ->
            insert_parameter_value(table, module, accessible, merged_param_val)

            {:ok, :timestamp_only, put_in(values, [module, accessible], merged_param_val),
             merged_param_val}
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
