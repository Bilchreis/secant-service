defmodule SecantService.UtilTest do
  use ExUnit.Case, async: true

  import SecantService.Util, only: [is_node_time: 1]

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
end
