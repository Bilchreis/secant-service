defmodule SecantService.PlotDB.Bands do
  @moduledoc """
  Which lines of a historical plot are drawn with a min/mean/max band, and
  what the chart hook draws the bands from: the envelopes of
  `SecantService.PlotDB.History`.
  """

  alias SecantService.PlotDB.DTypes.Scalar

  @doc """
  Whether a line (see `SecantService.PlotDB.lines/1`) may carry a band: a
  number that is no setpoint, and no stacked area, whose band would not sit on
  the drawn stack.
  """
  def eligible?(%{stacked?: true}), do: false

  def eligible?(%{setpoint?: false, param: %{datainfo: datainfo}}),
    do: Scalar.supported_type?(datainfo)

  def eligible?(_line), do: false

  @doc "Whether a line's first load is read as an envelope."
  def on_load?(line, :historical), do: eligible?(line)
  def on_load?(_line, _mode), do: false

  @doc """
  Marks a historical plot for the chart hook, if a line of it may carry a band:
  `_envelope` (the indexes of those series) and `_envelopes` (the payloads of
  the first load). `fetched` is a list of `{line, {values, timestamps,
  resolution}}`, the resolution with the line's `:envelope`.
  """
  def put(%{option: option} = plot, fetched, :historical) do
    indexes =
      for {line, _fetched} <- fetched,
          eligible?(line),
          index = series_index(option, line.series),
          index != nil,
          do: index

    case indexes do
      [] ->
        plot

      indexes ->
        payloads =
          for {line, {_values, _timestamps, resolution}} <- fetched,
              payload = payload(option, line.series, resolution[:envelope]),
              payload != nil,
              do: payload

        option =
          option
          |> Map.put(:_envelope, %{on: true, series: indexes})
          |> Map.put(:_envelopes, payloads)

        %{plot | option: option}
    end
  end

  def put(plot, _fetched, _mode), do: plot

  @doc """
  What the chart hook draws one band from, its `rows` being `[t, min, mean,
  max]`. nil without an envelope, or when the plot has no series of that name.
  """
  def payload(_option, _series, nil), do: nil

  def payload(option, series, envelope) do
    case series_index(option, series) do
      nil ->
        nil

      index ->
        %{
          seriesIndex: index,
          bucket_ms: envelope.bucket_ms,
          from: envelope.from_ms,
          until: envelope.until_ms,
          rows: envelope.rows
        }
    end
  end

  defp series_index(%{series: series}, name),
    do: Enum.find_index(series, &(Map.get(&1, :name) == name))
end
