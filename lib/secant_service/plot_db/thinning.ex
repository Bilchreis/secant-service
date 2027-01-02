defmodule SecantService.PlotDB.Thinning do
  @moduledoc "Thins a series of points so that narrow peaks and dips survive."

  @doc """
  Reduces `points` (`[{x, y}]`, ordered by `x`) to at most `2 * buckets`, the
  lowest and highest `y` of each of `buckets` equal chunks.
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
