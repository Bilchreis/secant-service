defmodule SecantService.AcquisitionRecorder do
  @moduledoc """
  Supervises the recording of acquisitions of one session:

    * one `SecantService.AcquisitionRecorder.Incremental` for each controller
      whose channels all support `_get_data_since`;
    * one `SecantService.AcquisitionRecorder.EndOfCycle` for all others.

  Returns `:ignore` for a node without recordable channels.

  Each runs under a `SecantService.BackoffSupervisor`, so one that crashes at
  every start stops neither the others nor the recording of the node's values.
  While it is down it is not registered, so the
  `SecantService.AcquisitionRecorder.Finaliser` leaves its unfinished cycles to
  the next one.
  """
  use Supervisor

  alias SecantService.Acquisition
  alias SecantService.AcquisitionRecorder.{EndOfCycle, Incremental}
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
            # restarted, it asks for what it missed while it was down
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
