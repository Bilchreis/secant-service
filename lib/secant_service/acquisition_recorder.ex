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

  Started, and started again when it goes down, by
  `SecantService.AcquisitionRecorder.Keeper`, the last child of
  `SecantService.NodeServices`; returns `:ignore` for nodes without recordable
  channels.
  """
  use Supervisor

  alias SecantService.Acquisition
  alias SecantService.AcquisitionRecorder.{Common, EndOfCycle, Incremental}

  @doc """
  With `restarted?: true`, the session was recorded until the recorder went
  down: an acquisition it has missed since is fetched if the node still has it.
  """
  def start_link(node_db, opts \\ []),
    do: Supervisor.start_link(__MODULE__, {node_db, Keyword.get(opts, :restarted?, false)})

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
  def init({node_db, restarted?}) do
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
            [] -> []
            _ -> [{EndOfCycle, {node_db, end_of_cycle, incremental_names}}]
          end

        incremental_children =
          Enum.map(incremental, fn {mod, channels} ->
            {Incremental, {node_db, mod.name, channels, restarted?}}
          end)

        Supervisor.init(end_of_cycle_children ++ incremental_children, strategy: :one_for_one)
    end
  end

  defp modules(%{modules: modules}) when is_list(modules), do: modules
  defp modules(_node_db), do: []
end
