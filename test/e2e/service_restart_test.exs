defmodule SecantService.E2E.ServiceRestartTest do
  @moduledoc """
  End to end: the service restarts while a real SEC node (the frappy demo
  cryostat), connected by hand, is recorded. Everything that connects to nodes
  and records them is stopped and started as in production, with the known nodes
  and the first sync of the NodeManager.
  """
  use ExUnit.Case, async: false

  require Ash.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias SecantService.FrappyServer
  alias SecantService.NodeSupervisor
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  @moduletag :frappy
  @moduletag :tmp_dir
  @moduletag :capture_log
  @moduletag timeout: 180_000

  @host ~c"127.0.0.1"

  setup %{tmp_dir: tmp_dir} do
    owner = Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)

    port = FrappyServer.free_tcp_port()
    frappy = FrappyServer.start(tmp_dir, port, equipment_id: "cryo")
    {:ok, agent} = Agent.start(fn -> frappy end)

    on_exit(fn ->
      FrappyServer.stop(Agent.get(agent, & &1))
      Agent.stop(agent)
    end)

    on_exit(fn ->
      Application.put_env(:secant_service, :start_node_manager, false)
      stop_service()
      start_service()
    end)

    Application.put_env(:secant_service, :start_node_manager, true)
    stop_service()
    start_service()

    {:ok, _} = SecantClient.NodeSupervisor.start_child(%{host: @host, port: port, manual: true})
    node_id = {@host, port}
    uuid = wait("the first session", fn -> NodeSupervisor.running_uuid(node_id) end)
    wait("a recording span", fn -> spans(uuid) != [] end)
    wait("three temperatures", fn -> length(temperatures(uuid)) >= 3 end)

    {:ok, node_id: node_id, uuid: uuid, agent: agent, frappy: frappy, tmp_dir: tmp_dir}
  end

  test "a node with the same description goes on in its session, with a gap", ctx do
    client = client_pid(ctx.node_id)
    stop_service()

    before = temperatures(ctx.uuid)
    assert [%{ended_at: %DateTime{} = stopped, end_reason: :stopped}] = spans(ctx.uuid)
    assert state(ctx.uuid) == :active

    start_service()
    wait("the node to be recorded again", fn -> length(spans(ctx.uuid)) == 2 end)
    wait("more temperatures", fn -> length(temperatures(ctx.uuid)) > length(before) + 2 end)

    assert client_pid(ctx.node_id) not in [nil, client]
    assert NodeSupervisor.running_uuid(ctx.node_id) == ctx.uuid
    assert [%{state: :active}] = sessions(ctx.node_id)

    assert [%{ended_at: ^stopped}, %{ended_at: nil, started_at: started}] = spans(ctx.uuid)
    assert DateTime.after?(started, stopped)

    # The node sends all its values again when it is activated
    for parameter <- SecNodes.parameters_of_node!(ctx.uuid) do
      times = parameter.id |> SecNodes.readings!() |> Enum.map(& &1.timestamp)
      assert times == Enum.uniq(times), "#{parameter.name} has a reading twice"
    end
  end

  test "a node reconfigured during the pause gets a new session", ctx do
    stop_service()
    before = length(temperatures(ctx.uuid))

    FrappyServer.stop(ctx.frappy)
    {_, port} = ctx.node_id
    frappy = FrappyServer.start(ctx.tmp_dir, port, equipment_id: "cryo", description: "changed")
    Agent.update(ctx.agent, fn _ -> frappy end)

    start_service()

    uuid =
      wait("the new session", fn ->
        uuid = NodeSupervisor.running_uuid(ctx.node_id)
        uuid not in [nil, ctx.uuid] && uuid
      end)

    wait("temperatures of the new session", fn -> length(temperatures(uuid)) >= 2 end)
    wait("the old session to be archived", fn -> state(ctx.uuid) != :active end)
    assert state(uuid) == :active
    assert length(temperatures(ctx.uuid)) == before
    assert [%{end_reason: :stopped}] = spans(ctx.uuid)
  end

  defp stop_service,
    do: :ok = Supervisor.terminate_child(SecantService.Supervisor, SecantService.NodeRuntime)

  defp start_service do
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, SecantService.NodeRuntime)
    wait("the recording group", fn -> Process.whereis(SecantService.NodeSupervisor) end)
  end

  defp wait(what, fun), do: FrappyServer.wait_until(30_000, what, fun)

  defp client_pid(node_id) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, node_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp state(uuid), do: Ash.get!(SecNode, uuid).state
  defp spans(uuid), do: SecNodes.spans_of_session!(uuid)

  defp sessions({_host, port}), do: SecNode |> Ash.Query.filter(port == ^port) |> Ash.read!()

  defp temperatures(uuid) do
    [value] =
      uuid
      |> SecNodes.parameters_of_node!()
      |> Enum.filter(&(&1.module.name == "cryo" and &1.name == "value"))

    SecNodes.readings!(value.id)
  end
end
