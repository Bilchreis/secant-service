defmodule SecantService.UtilTest do
  use ExUnit.Case, async: true

  import SecantService.Util, only: [is_node_time: 1, is_unix_ms: 1]

  alias SecantService.AcquisitionRecorder.Common
  alias SecantService.Util

  test "is_node_time/1: the years 0 to 9999, which every unit can be converted to" do
    for t <- [-62_167_219_200, 0, 1_700_000_000.5, 253_402_300_799, 253_402_300_799.0] do
      assert is_node_time(t)

      for {factor, unit} <- [{1_000, :millisecond}, {1_000_000, :microsecond}],
          do: assert({:ok, _} = DateTime.from_unix(round(t * factor), unit))
    end

    for t <-
          [-62_167_219_201, 253_402_300_799.5, 1.0e308, -1.0e308, Integer.pow(10, 400)] ++
            [nil, "1700000000", %{}],
        do: refute(is_node_time(t))
  end

  test "is_unix_ms/1: the same years" do
    for ms <- [Util.min_unix_ms(), 0, 253_402_300_799_999] do
      assert is_unix_ms(ms)
      assert ms |> Util.from_ms() |> Util.to_ms() == ms
    end

    for ms <- [Util.min_unix_ms() - 1, 253_402_300_800_000, 1.0, nil], do: refute(is_unix_ms(ms))
  end

  test "a `t` finer than a microsecond is one time everywhere" do
    t = 1_798_848_000.123_456_7
    stored = ~U[2027-01-02 00:00:00.123456Z]

    assert Util.from_node_time(t) == stored
    assert Common.at(%{t: t}) == stored
    assert Util.node_time_ms(t) == DateTime.to_unix(stored, :millisecond)
    # drawn at the millisecond its stored reading has
    assert Util.node_time_ms(1_798_848_000.123_9) == 1_798_848_000_123
  end
end
