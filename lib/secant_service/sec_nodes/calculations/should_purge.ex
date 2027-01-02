defmodule SecantService.SecNodes.Calculations.ShouldPurge do
  @moduledoc """
  Whether the trash retention period (`:trash_retention_days`) of a trashed
  node is over.
  """

  use Ash.Resource.Calculation

  @impl true
  def expression(_opts, _context) do
    trash_retention_days = Application.get_env(:secant_service, :trash_retention_days, 7)

    expr(state == :trashed and retention_started_at < ago(^trash_retention_days, :day))
  end
end
