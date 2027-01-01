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

  # No pause is left from a crash in another test, or for the next one. And
  # the test process is subscribed to nothing: with few CPU cores a PubSub has
  # one partition only, which would take it along.
  setup do
    previous = Application.fetch_env(:secant_service, :systems)
    Application.put_env(:secant_service, :systems, [PowerSupply, VectorMagnet])
    Enum.each(@helpers, &restart/1)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end

      Enum.each(@helpers, &restart/1)
    end)
  end

  defp restart(helper) do
    :ok = Supervisor.terminate_child(SecantService.Supervisor, helper)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, helper)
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

  defp topics(pubsub, pid), do: pubsub |> Registry.keys(pid) |> Enum.sort()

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

    for pubsub <- [SecantService.PubSub, :secant_client_pubsub] do
      test "#{inspect(helper)} follows the nodes again after a loss in #{inspect(pubsub)}" do
        helper = unquote(helper)
        before = Process.whereis(helper)
        # once its start is over
        :sys.get_state(helper)

        topics =
          for p <- [SecantService.PubSub, :secant_client_pubsub], do: {p, topics(p, before)}

        assert Enum.all?(topics, fn {_, topics} -> topics != [] end)

        unquote(pubsub) |> partition(before) |> kill()

        # each subscription once
        eventually(fn ->
          pid = Process.whereis(helper)
          pid != nil and Enum.all?(topics, fn {p, topics} -> topics(p, pid) == topics end)
        end)

        # the client's PubSub also restarts with the node runtime: open pages
        # keep their tabs then
        if unquote(pubsub) == :secant_client_pubsub, do: assert(Process.whereis(helper) == before)

        node_id = unique_node_id()
        state = connect_node(node_id, description(node_id))
        eventually(fn -> knows(helper, node_id) == true end)
        disconnect_node(state)
        eventually(fn -> knows(helper, node_id) == false end)
      end
    end
  end
end
