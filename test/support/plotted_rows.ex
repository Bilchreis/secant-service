defmodule SecantService.PlottedRows do
  @moduledoc "Recorded acquisition samples as the x–y plots read them."

  alias SecantService.AcquisitionData

  # 2100-01-01, in microseconds
  @until_us 4_102_444_800_000_000

  @doc """
  The samples of the controller of `cycle` in its session as
  `[t_us, value, ...]`, a value for each of `roles` (one or two). Cycles whose
  channels do not line up have none. The time range `:window`
  (`{from_us, to_us}`) is open unless given; the other options are those of
  `AcquisitionData.xy_window/4`.
  """
  def plotted_rows(cycle, roles, opts \\ []) do
    {{from_us, to_us}, opts} = Keyword.pop(opts, :window, {0, @until_us})

    %{
      sec_node_id: cycle.sec_node_id,
      controller: cycle.controller,
      y_role: List.first(roles),
      x_role: List.last(roles)
    }
    |> AcquisitionData.xy_window(from_us, to_us, opts)
    |> Enum.map(&Enum.take(&1, 1 + length(roles)))
  end
end
