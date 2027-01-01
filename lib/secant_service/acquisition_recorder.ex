defmodule SecantService.AcquisitionRecorder do
  @moduledoc """
  Supervises acquisition recording for one node session, splitting controllers
  by protocol:

    * `SecantService.AcquisitionRecorder.EndOfCycle` — one process for all
      controllers fetched at cycle end via `get_data` / `_get_data` (only
      started when the node has at least one such controller).
    * `SecantService.AcquisitionRecorder.Incremental` — one ID-driven process
      per controller whose channels all support `_get_data_since`.

  Chunk joining and cleanup run outside `SecantService.NodeServices` in
  `SecantService.AcquisitionRecorder.Finaliser`, so large database joins
  never block live polling and orphaned chunks after service restarts or
  session archiving are finalised automatically.

  Each of these processes runs under a `SecantService.BackoffSupervisor`. So one
  that crashes at every start stops neither the recorders of the other
  controllers nor the recording of the node's values. While it is down it is not
  registered as ready or polling, so the finaliser leaves the unfinished cycles
  of its controllers to the next one.

  Last child of `SecantService.NodeServices`; returns `:ignore` for nodes
  without recordable channels.
  """
  use Supervisor

  alias SecantService.Acquisition
  alias SecantService.AcquisitionRecorder.{Common, EndOfCycle, Incremental}
  alias SecantService.BackoffSupervisor

  def start_link(node_db), do: Supervisor.start_link(__MODULE__, node_db)

  def child_spec(node_db) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [node_db]},
      type: :supervisor,
      shutdown: :infinity
    }
  end

  # -- status codes (delegated for callers/tests) --------------------------------

  @doc false
  defdelegate busy?(code), to: Common
  @doc false
  defdelegate preparing?(code), to: Common
  @doc false
  defdelegate prepared?(code), to: Common

  # -- Supervisor ----------------------------------------------------------------

  @impl true
  def init(node_db) do
    case Acquisition.recordable_controllers(modules(node_db)) do
      [] ->
        :ignore

      controllers ->
        {incremental, end_of_cycle} =
          Enum.split_with(controllers, fn {_mod, channels} ->
            Acquisition.incremental?(channels)
          end)

        incremental_names = Enum.map(incremental, fn {mod, _} -> mod.name end)

        end_of_cycle_children =
          case end_of_cycle do
            [] ->
              []

            _ ->
              [
                kept_running(node_db, "end of cycle",
                  child: {EndOfCycle, {node_db, end_of_cycle, incremental_names}}
                )
              ]
          end

        incremental_children =
          Enum.map(incremental, fn {mod, channels} ->
            # an acquisition it has missed while it was down is fetched
            kept_running(node_db, mod.name,
              child: {Incremental, {node_db, mod.name, channels, false}},
              restart_as: {Incremental, {node_db, mod.name, channels, true}}
            )
          end)

        Supervisor.init(end_of_cycle_children ++ incremental_children, strategy: :one_for_one)
    end
  end

  defp kept_running(node_db, what, opts) do
    defaults = [
      label: "The acquisition recorder (#{what}) of #{node_db.uuid}",
      min_pause: Application.get_env(:secant_service, :node_retry_interval, 2_000)
    ]

    {BackoffSupervisor, defaults ++ opts}
  end

  defp modules(%{modules: modules}) when is_list(modules), do: modules
  defp modules(_node_db), do: []
end
