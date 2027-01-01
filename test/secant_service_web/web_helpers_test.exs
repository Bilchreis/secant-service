defmodule SecantServiceWeb.WebHelpersTest do
  @moduledoc """
  The two processes that prepare data for the pages, as the application runs
  them: a crash of one never ends the service, and both follow the nodes again
  after they have lost their subscriptions.
  """
  use SecantService.NodeCase, async: false

  import SecantServiceWeb.SystemViewFixtures, only: [description: 1]

  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SystemNav.Cache
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @moduletag :capture_log
  @helpers [Cache, DistributedSystems]

  # No pause is left from a crash in another test, or for the next one
  # (`NodeCase` does this for `DistributedSystems`). And the test process is
  # subscribed to nothing: with few CPU cores a PubSub has one partition only,
  # which would take it along.
  setup do
    previous = Application.fetch_env(:secant_service, :systems)
    Application.put_env(:secant_service, :systems, [PowerSupply, VectorMagnet])
    restart_cache()

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end

      restart_cache()
    end)
  end

  defp restart_cache do
    :ok = Supervisor.terminate_child(SecantService.Supervisor, Cache)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, Cache)
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
  end

  defp running(helper), do: eventually(fn -> Process.whereis(helper) end)

  # the partition of `pubsub` that holds the subscriptions of `pid`
  defp partition(pubsub, pid) do
    {:links, links} = Process.info(pid, :links)

    Enum.find_value(Supervisor.which_children(pubsub), fn {_, partition, _, _} ->
      partition in links && partition
    end)
  end

  # what each of `pids` is subscribed to, in both PubSubs
  defp topics(pids) do
    for pid <- pids,
        pubsub <- [SecantService.PubSub, :secant_client_pubsub],
        do: pubsub |> Registry.keys(pid) |> Enum.sort()
  end

  # what each helper knows of a node: nil, or whether it is connected
  defp knows(Cache, node_id) do
    case Cache.get_node(node_id) do
      {:ok, {_uuid, [entry | _]}} -> entry.online?
      _ -> nil
    end
  end

  defp knows(DistributedSystems, node_id) do
    case :sys.get_state(DistributedSystems).nodes do
      %{^node_id => {_node, connected?}} -> connected?
      _ -> nil
    end
  end

  for helper <- @helpers do
    test "#{inspect(helper)} crashing more often than a supervisor allows leaves the service alone" do
      app = Process.whereis(SecantService.Supervisor)
      for _ <- 1..4, do: unquote(helper) |> running() |> kill()

      running(unquote(helper))
      assert Process.whereis(SecantService.Supervisor) == app
    end
  end

  for pubsub <- [SecantService.PubSub, :secant_client_pubsub] do
    test "both follow the nodes again after a loss in #{inspect(pubsub)}" do
      # it is subscribed as well, and would go with a partition
      :ok = stop_supervised(NodeManager)

      before = Enum.map(@helpers, &Process.whereis/1)
      # once their start is over
      Enum.each(before, &:sys.get_state/1)
      topics = topics(before)
      refute [] in topics

      before |> Enum.map(&partition(unquote(pubsub), &1)) |> Enum.uniq() |> Enum.each(&kill/1)

      # each subscription once
      eventually(fn ->
        pids = Enum.map(@helpers, &Process.whereis/1)
        nil not in pids and topics(pids) == topics
      end)

      # the client's PubSub also restarts with the node runtime: open pages
      # keep their tabs then
      if unquote(pubsub) == :secant_client_pubsub,
        do: assert(Enum.map(@helpers, &Process.whereis/1) == before)

      start_supervised!({NodeManager, periodic_sync: false})
      node_id = unique_node_id()
      state = connect_node(node_id, description(node_id))
      for helper <- @helpers, do: eventually(fn -> knows(helper, node_id) == true end)
      disconnect_node(state)
      for helper <- @helpers, do: eventually(fn -> knows(helper, node_id) == false end)
    end
  end
end
