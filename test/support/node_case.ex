defmodule SecantService.NodeCase do
  @moduledoc """
  Case for node lifecycle tests (`async: false` required: node services,
  `NodeManager`, and client registries are global).
  """
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox
  alias SecantService.FinaliserJobs
  alias SecantServiceWeb.DistributedSystems

  using do
    quote do
      import SecantService.NodeFixtures
      alias SecantService.{FakeNodeStatem, NodeManager, NodeSupervisor, NodeValues, PlotCache}
      alias SecantService.SecNodes.SecNode
    end
  end

  setup tags do
    setup_node_manager(tags)
  end

  def setup_node_manager(tags) do
    pid = Sandbox.start_owner!(SecantService.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)

    # LIFO on_exit: reset DistributedSystems, stop node services, drain finaliser
    # handovers, then stop the sandbox owner
    on_exit(&FinaliserJobs.stored/0)
    on_exit(&stop_all_node_services/0)
    on_exit(fn -> restart_distributed_systems(nil) end)
    restart_distributed_systems(SecantService.DistributedSystems)
    start_supervised!({SecantService.NodeManager, periodic_sync: false})
    :ok
  end

  @doc "Restarts the process that assembles systems, with `records` as its database."
  def restart_distributed_systems(records \\ SecantService.DistributedSystems) do
    Application.put_env(:secant_service, :distributed_system_records, records)
    :ok = Supervisor.terminate_child(SecantService.Supervisor, DistributedSystems)
    {:ok, _} = Supervisor.restart_child(SecantService.Supervisor, DistributedSystems)
  end

  def stop_all_node_services do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(SecantService.NodeSupervisor) do
      DynamicSupervisor.terminate_child(SecantService.NodeSupervisor, pid)
    end
  end
end
