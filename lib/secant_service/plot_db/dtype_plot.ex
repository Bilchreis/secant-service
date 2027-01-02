defmodule SecantService.PlotDB.DTypePlot do
  @moduledoc """
  The behaviour of the modules that plot one SECoP data type, and the lookup
  of the module for a datainfo.
  """

  @doc "The ECharts series of one struct member (see `DTypes.Struct`)."
  @callback build_series(
              name :: String.t(),
              ts :: [integer],
              vals :: [term],
              datainfo :: map
            ) :: [map]

  @doc "The updates of the series `series_name` for readings `{value, ms}`, live or of a window."
  @callback series_updates(
              option :: map,
              datapoints :: [{term, integer}],
              series_name :: String.t()
            ) :: [map]

  @callback supported_type?(datainfo :: map) :: boolean

  @registered [
    SecantService.PlotDB.DTypes.Struct,
    SecantService.PlotDB.DTypes.ArrayHeatmap,
    SecantService.PlotDB.DTypes.Enum,
    SecantService.PlotDB.DTypes.Scalar
  ]

  @doc "The module that plots `datainfo`, or nil."
  def for_datainfo(nil), do: nil

  def for_datainfo(datainfo) do
    Enum.find(@registered, fn mod -> mod.supported_type?(datainfo) end)
  end
end
