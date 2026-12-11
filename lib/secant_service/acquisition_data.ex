defmodule SecantService.AcquisitionData do
  @moduledoc """
  Reading recorded acquisition data back (see
  `SecantService.AcquisitionRecorder` for how it is recorded).

  Channels of one cycle are paired by index: they belong to the same
  controller, and when they are one-dimensional and equally long, sample `k`
  of each was taken together (nodebook feeds all channels equally long
  columns). A shared matrix dimension name could pair matrices later.
  """
  require Ash.Query

  alias SecantService.AcquisitionData.Decode
  alias SecantService.SecNodes
  alias SecantService.SecNodes.AcquisitionChannelData

  @doc """
  The channels of `roles` of a cycle as rows `[t_us, v1, ..., vn]`, one per
  sample index in index order, where `t_us` is the cycle's start plus the
  `t` channel's value (seconds) in microseconds since the Unix epoch, and
  `v1..vn` the values of `roles` in that order. This is the shape of
  `SecantService.PlotDB.XY.aligned/2`, so recorded cycles can be a source of
  the x–y plots.

  Reads the thinned copies (at most about 20 000 rows) unless `full: true`.
  A sample whose time is not a number (NaN) is left out; other values that
  are NaN are nil.

  Errors: `:not_found` (no such cycle), `:no_time_channel` (no `t` channel
  stored), `:not_aligned` (a channel of `roles` is missing, not
  one-dimensional, or of another length).

  Two queries: the cycle, and the rows of the channels with only the column
  read (`thin` or `data`).
  """
  def aligned_rows(cycle_id, roles, opts \\ []) when is_list(roles) do
    full? = Keyword.get(opts, :full, false)
    column = if full?, do: :data, else: :thin

    channels =
      AcquisitionChannelData
      |> Ash.Query.filter(role in ^["t" | roles])
      |> Ash.Query.load([column])

    case SecNodes.get_acquisition_cycle(cycle_id,
           load: [channel_data: channels],
           not_found_error?: false
         ) do
      {:ok, %{} = cycle} -> rows(cycle, roles, column)
      _ -> {:error, :not_found}
    end
  end

  defp rows(cycle, roles, column) do
    by_role = Map.new(cycle.channel_data, &{&1.role, &1})

    with {:ok, t} <- fetch_time(by_role),
         {:ok, channels} <- fetch_channels(by_role, roles),
         :ok <- aligned([t | channels], column) do
      start = origin(cycle)
      [times | values] = Enum.map([t | channels], &numbers(&1, column))

      rows =
        [times | values]
        |> Enum.zip_with(& &1)
        |> Enum.flat_map(fn
          [t | vs] when is_number(t) -> [[start + round(t * 1_000_000) | vs]]
          _ -> []
        end)

      {:ok, rows}
    end
  end

  # the node's start of the acquisition (its id), or else the cycle's start
  defp origin(%{acquisition: id}) when is_number(id) and id > 0, do: round(id * 1_000_000)
  defp origin(cycle), do: DateTime.to_unix(cycle.started_at, :microsecond)

  defp fetch_time(%{"t" => t}), do: {:ok, t}
  defp fetch_time(_by_role), do: {:error, :no_time_channel}

  defp fetch_channels(by_role, roles) do
    channels = Enum.map(roles, &Map.get(by_role, &1))
    if Enum.all?(channels), do: {:ok, channels}, else: {:error, :not_aligned}
  end

  defp aligned(channels, column) do
    one_dimensional? = Enum.all?(channels, &match?([_], &1.len))

    lengths =
      channels |> Enum.map(&{&1.len, column == :data or is_binary(&1.thin)}) |> Enum.uniq()

    if one_dimensional? and match?([{_, true}], lengths), do: :ok, else: {:error, :not_aligned}
  end

  defp numbers(channel, :thin), do: Decode.to_numbers("<f8", channel.thin)
  defp numbers(channel, :data), do: Decode.to_numbers(channel.elementtype, channel.data)
end
