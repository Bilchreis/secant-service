defmodule SecantService.SecNodes.Calculations.ShouldCleanup do
  @moduledoc """
  Whether the data retention period (`:data_retention_days`) of an archived,
  non-favourite node is over.
  """

  use Ash.Resource.Calculation

  @impl true
  def expression(_opts, _context) do
    retention_days = Application.get_env(:secant_service, :data_retention_days, 30)

    expr(
      state == :archived and favourite == false and
        retention_started_at < ago(^retention_days, :day)
    )
  end
end
