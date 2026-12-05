defmodule SecantService.SecNodes.Calculations.ShouldCleanup do
  @moduledoc """
  Whether an archived, non-favourite node is older than the data retention
  period (`:data_retention_days`).
  """

  use Ash.Resource.Calculation

  @impl true
  def expression(_opts, _context) do
    retention_days = Application.get_env(:secant_service, :data_retention_days, 30)

    expr(state == :archived and favourite == false and updated_at < ago(^retention_days, :day))
  end
end
