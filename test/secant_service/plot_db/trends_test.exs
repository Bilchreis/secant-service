defmodule SecantService.PlotDB.TrendsTest do
  @moduledoc """
  The thinned readings of several parameters over one stretch: the extremes
  of each bucket, the reading in force at its start, and what is left out.
  """
  # not async: creates chunks of the readings hypertable
  use SecantService.DataCase, async: false

  alias SecantService.PlotDB.Trends

  @t0 1_772_445_600_000

  # readings as {ms after @t0, value}
  defp record(parameter, readings) do
    insert_readings!(
      parameter,
      Enum.map(readings, fn {t, v} -> {v, DateTime.from_unix!(@t0 + t, :millisecond)} end)
    )
  end

  defp number(type \\ "double"), do: generate(parameter(datainfo: %{"type" => type}))

  defp load(params, held, from, to) do
    ids = Enum.map(params, & &1.id)

    ids
    |> Trends.load(Enum.map(held, & &1.id), @t0 + from, @t0 + to, 5_000)
    |> Map.new(fn {id, points} -> {id, Enum.map(points, fn [t, v] -> [t - @t0, v] end)} end)
  end

  test "each bucket keeps its lowest and highest reading, in time order" do
    p = number()
    record(p, for(i <- 0..99, do: {i * 100, if(i == 42, do: 99.0, else: i / 100)}))

    assert load([p], [], 0, 10_000)[p.id] ==
             [[0, 0.0], [4_200, 99.0], [5_000, 0.5], [9_900, 0.99]]
  end

  test "both ends belong to the stretch, and each parameter has its own line" do
    {a, b} = {number(), number("int")}
    record(a, [{0, 1.0}, {10_000, 2.0}, {10_001, 3.0}])
    record(b, [{5_000, 7}])

    assert load([a, b], [], 0, 10_000) == %{
             a.id => [[0, 1.0], [10_000, 2.0]],
             b.id => [[5_000, 7.0]]
           }
  end

  test "a held parameter starts with the reading in force" do
    {held, other, none} = {number(), number(), number()}
    record(held, [{0, 1.0}, {1_000, 2.0}, {70_000, 3.0}])
    record(other, [{0, 1.0}])

    assert load([held, other, none], [held, none], 60_000, 80_000) ==
             %{held.id => [[60_000, 2.0], [70_000, 3.0]]}
  end

  test "nothing asked for" do
    assert Trends.load([], [], @t0, @t0 + 1, 5_000) == %{}
  end
end
