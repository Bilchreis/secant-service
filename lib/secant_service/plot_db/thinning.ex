defmodule SecantService.PlotDB.Thinning do
  @moduledoc """
  Min/max chunk thinning for 1-D series (`[{x, y}]`), preserving narrow peaks
  and dips while keeping output points in ascending `x` order.
  """

  @doc """
  Reduces `points` (`[{x, y}]`, already ordered by `x`) to at most
  `2 * buckets` points by keeping the min and max `y` of each equal-count
  chunk, ordered by `x`. Lists with at most `2 * buckets` points pass through
  unchanged.
  """
  def minmax(points, buckets) when is_list(points) and is_integer(buckets) and buckets > 0 do
    if length(points) <= 2 * buckets do
      points
    else
      chunk_size = ceil(length(points) / buckets)

      points
      |> Enum.chunk_every(chunk_size)
      |> Enum.flat_map(fn chunk ->
        lo = Enum.min_by(chunk, &elem(&1, 1))
        hi = Enum.max_by(chunk, &elem(&1, 1))
        [lo, hi] |> Enum.uniq() |> Enum.sort_by(&elem(&1, 0))
      end)
    end
  end
end
