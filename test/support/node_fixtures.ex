defmodule SecantService.NodeFixtures do
  @moduledoc "Builds fake `secant_client` node states and drives node lifecycle events in tests."
  import ExUnit.Callbacks, only: [start_supervised!: 1, stop_supervised: 1]
  import ExUnit.Assertions

  alias SecantService.FakeNodeStatem
  alias SecantService.NodeManager

  @client_pubsub :secant_client_pubsub

  @status_datainfo %{
    type: "tuple",
    members: [
      %{type: "enum", members: %{IDLE: 100, WARN: 200, BUSY: 300, ERROR: 400}},
      %{type: "string"}
    ]
  }

  @doc "A node id of its own for each test, so that tests never share client tables or registry keys."
  def unique_node_id do
    {~c"127.0.0.1", 20_000 + System.unique_integer([:positive, :monotonic])}
  end

  @doc """
  A raw SECoP describe message (atom keys, as the parser decodes it). `modules` maps module names to parameter
  names, e.g. `%{"temp" => ["value", "status"]}`; "status" gets a status datainfo, all others are doubles.
  """
  def raw_description(equipment_id, modules) do
    %{
      equipment_id: equipment_id,
      description: "test node #{equipment_id}",
      firmware: "test firmware",
      modules:
        Map.new(modules, fn {module, params} ->
          {String.to_atom(module),
           %{
             description: "module #{module}",
             interface_classes: ["Readable"],
             implementation: "test.#{module}",
             accessibles:
               Map.new(params, fn param ->
                 datainfo = if param == "status", do: @status_datainfo, else: %{type: "double"}

                 {String.to_atom(param),
                  %{datainfo: datainfo, readonly: param != "target", description: param}}
               end)
           }}
        end)
    }
  end

  @doc ~S|Sets the `systems` property (RFC-104), e.g. `%{psu: %{system: "PowerSupply:0", modules: %{current: "cur"}}}`.|
  def put_systems(raw_description, systems), do: Map.put(raw_description, :systems, systems)

  @doc "Builds a `SecantClient.NodeStatem` state map for an initialized node."
  def node_state(node_id, raw_description, uuid \\ Ecto.UUID.generate()) do
    {host, port} = node_id

    %{
      host: host,
      port: port,
      node_id: node_id,
      pubsub_topic: topic(node_id),
      equipment_id: raw_description.equipment_id,
      reconnect_backoff: 5000,
      description:
        SecantClient.Parser.parse_node_description(raw_description, %{host: host, port: port}),
      raw_description: raw_description,
      active: true,
      uuid: uuid,
      error: false,
      state: :initialized,
      disconnected_at: nil,
      manual: false,
      last_seen_update_ts: nil,
      idn: nil
    }
  end

  def topic({host, port}), do: "#{host}:#{port}"

  @doc """
  A node appears in the client: fills its value table, starts a `FakeNodeStatem`, and broadcasts `:new_node`.
  Returns the node state.
  """
  def connect_node(node_id, raw_description, opts \\ []) do
    seed_node_table(node_id, raw_description)
    state = node_state(node_id, raw_description)
    start_supervised!({FakeNodeStatem, {node_id, state, opts}})
    broadcast("new_node", {:new_node, topic(node_id), state})
    state
  end

  @doc "The node reconnects with a new description and uuid: broadcasts `:description_change`. Returns the state."
  def change_description(node_id, raw_description, uuid \\ Ecto.UUID.generate()) do
    seed_node_table(node_id, raw_description)
    state = node_state(node_id, raw_description, uuid)
    FakeNodeStatem.put_state(node_id, state)
    broadcast("descriptive_data_change", {:description_change, topic(node_id), state})
    state
  end

  @doc "Marks `state` `:disconnected` at `at` and broadcasts `:state_change`. Returns the new state."
  def disconnect_node(state, at \\ DateTime.utc_now()),
    do: update_node(%{state | state: :disconnected, disconnected_at: at})

  def update_node(%{node_id: node_id} = state) do
    FakeNodeStatem.put_state(node_id, state)
    broadcast("state_change", {:state_change, topic(node_id), state})
    state
  end

  def remove_node(node_id), do: stop_supervised({FakeNodeStatem, node_id})

  @doc "Seeds the client ETS table (owned by the calling process) with initial data reports."
  def seed_node_table(node_id, raw_description) do
    {:ok, table} = SecantClient.NodeTable.start(node_id)

    for {module, %{accessibles: accessibles}} <- raw_description.modules,
        {param, _} <- accessibles do
      value = if param == :status, do: [100, "idle"], else: 1.0
      :ets.insert(table, {{:data_report, module, param}, [value, %{t: 1_700_000_000.0}]})
    end

    table
  end

  def broadcast(topic, message), do: Phoenix.PubSub.broadcast(@client_pubsub, topic, message)

  def send_value_update({host, port}, module, param, data_report) do
    Phoenix.PubSub.broadcast(
      @client_pubsub,
      "value_update:#{host}:#{port}",
      {:value_update, module, param, data_report}
    )
  end

  @doc """
  Waits until the writer of the session has stored the values known at its start.
  It runs one write at a time, and ignores a flush meanwhile.
  """
  def initial_written(uuid) do
    eventually(fn ->
      [{pid, _}] = Registry.lookup(Registry.NodeDBWriter, uuid)
      match?(%{queued: 0, in_flight: nil}, :sys.get_state(pid))
    end)
  end

  @doc """
  Waits until the NodeManager has handled everything broadcast so far: PubSub delivers locally before
  `broadcast/3` returns. A test that ends with a node closed needs it too, as pages drop the node before its
  session is archived, which must end before the sandbox does.
  """
  def flush_node_manager, do: :sys.get_state(NodeManager)

  @doc "Modules and their parameters as served by the running node services."
  def served_modules(node_id) do
    {:ok, {node_db, values}} = SecantService.NodeValues.get_snapshot(node_id)

    from_db =
      Map.new(node_db.modules, fn m ->
        {m.name, m.parameters |> Enum.map(& &1.name) |> Enum.sort()}
      end)

    from_values = Map.new(values, fn {m, params} -> {m, params |> Map.keys() |> Enum.sort()} end)
    assert from_db == from_values, "node description and values of the services disagree"
    from_db
  end

  def sorted(modules), do: Map.new(modules, fn {m, params} -> {m, Enum.sort(params)} end)

  @doc "Polls `fun` until truthy (for work in unlinked tasks)."
  def eventually(fun, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    case fun.() do
      result when result not in [nil, false] ->
        result

      _ ->
        if System.monotonic_time(:millisecond) > deadline do
          flunk("condition not met in time")
        else
          Process.sleep(5)
          do_eventually(fun, deadline)
        end
    end
  end
end
