defmodule SecantService.NodeRuntimeTest do
  @moduledoc """
  A registry or the client's PubSub dying must restart the node connections
  and recording, never the application.
  """
  use ExUnit.Case, async: false

  import SecantService.NodeFixtures, only: [eventually: 2]

  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav

  @moduletag :capture_log

  defp pid(name), do: Process.whereis(name)

  defp kill(name) do
    old = pid(name)
    Process.exit(old, :kill)
    eventually(fn -> pid(name) not in [nil, old] end, 10_000)
  end

  # every child is up again, so the next test (and the next kill) starts clean
  defp settled do
    eventually(
      fn ->
        children = runtime_children()

        # the recording group is started from outside, once the rest runs
        children != [] and Enum.all?(children, fn {_, pid, _, _} -> is_pid(pid) end) and
          pid(SecantService.NodeSupervisor) != nil
      end,
      10_000
    )
  end

  # the node runtime itself may be restarting
  defp runtime_children do
    Supervisor.which_children(SecantService.NodeRuntime)
  catch
    :exit, _ -> []
  end

  # once each is subscribed to the client's PubSub, exactly once to each topic
  defp web_helpers do
    helpers = Enum.map([SystemNav.Cache, DistributedSystems], &pid/1)
    topics = fn helper -> Enum.sort(Registry.keys(:secant_client_pubsub, helper)) end
    both = ["new_node", "state_change"]
    eventually(fn -> Enum.all?(helpers, &(topics.(&1) == both)) end, 10_000)
    helpers
  end

  # Every test gets a node runtime of its own. The restarts an earlier test
  # caused count towards the runtime's limit (3 in 5 s) for a few seconds
  # more, and one restart too many restarts the whole runtime, not just the
  # children a test expects.
  setup do
    settled()
    restart_runtime()
    {:ok, app: pid(SecantService.Supervisor), runtime: pid(SecantService.NodeRuntime)}
  end

  defp restart_runtime do
    :ok = Supervisor.terminate_child(SecantService.Supervisor, SecantService.NodeRuntime)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, SecantService.NodeRuntime)
    settled()
  end

  # A supervisor that is killed leaves its children behind for a moment,
  # still holding their names. Whether the restart in place succeeds or the
  # whole node runtime starts over is a race; the application must win both.
  # (Three of them: each may cost the application one of its three restarts.)
  for name <- [Registry.NodeValues, :secant_client_pubsub, SecantClient.Supervisor] do
    test "killing #{inspect(name)} does not stop the application", %{app: app} do
      helpers = web_helpers()
      kill(unquote(name))
      settled()

      # what serves the pages goes on, subscribed again once
      assert web_helpers() == helpers

      assert pid(SecantService.Supervisor) == app
      assert Phoenix.PubSub.subscribe(:secant_client_pubsub, "new_node") == :ok
      assert Registry.lookup(Registry.NodeServices, :nobody) == []
    end
  end

  test "a services registry that stops restarts what comes after it", %{app: app, runtime: rt} do
    client = pid(SecantClient.Supervisor)
    before = pid(Registry.NodeDBWriter)
    after_it = [pid(Registry.NodeServices), pid(SecantService.NodeSupervisor)]

    # the way a supervisor ends when its children crash too often: it stops
    # them first
    Supervisor.stop(Registry.NodeValues, :shutdown)
    settled()

    assert pid(Registry.NodeServices) not in after_it
    assert pid(SecantService.NodeSupervisor) not in after_it
    # what comes before it is left alone: the nodes stay connected
    assert pid(SecantClient.Supervisor) == client
    assert pid(Registry.NodeDBWriter) == before
    assert pid(SecantService.NodeRuntime) == rt
    assert pid(SecantService.Supervisor) == app
  end

  test "a new node runtime is a new run: the spans of the last one are forgotten", %{runtime: rt} do
    table = :secant_service_recording_run
    assert :ets.info(table, :owner) == rt
    :ets.insert(table, {"a span"})

    # not killed: that would be the fourth restart (see above)
    restart_runtime()

    assert :ets.info(table, :owner) == pid(SecantService.NodeRuntime)
    assert :ets.tab2list(table) == []
  end

  test "the client stopping restarts the registries and the NodeSupervisor",
       %{app: app, runtime: rt} do
    registry = pid(Registry.NodeServices)
    node_supervisor = pid(SecantService.NodeSupervisor)

    Supervisor.stop(SecantClient.Supervisor, :shutdown)
    settled()

    assert pid(Registry.NodeServices) != registry
    assert pid(SecantService.NodeSupervisor) != node_supervisor
    assert pid(SecantService.NodeRuntime) == rt
    assert pid(SecantService.Supervisor) == app
  end
end
