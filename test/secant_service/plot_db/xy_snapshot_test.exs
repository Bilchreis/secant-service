defmodule SecantService.PlotDB.XYSnapshotTest do
  @moduledoc """
  A load's statements share one snapshot: outside the tests' sandbox, which
  holds every connection in a transaction of its own and so runs them
  without one.
  """
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL
  alias SecantService.PlotDB.XY
  alias SecantService.PlotDB.XY.Quantity
  alias SecantService.Repo

  setup do
    :ok = SQL.Sandbox.checkout(Repo, sandbox: false)
  end

  test "runs in a repeatable-read transaction" do
    show = fn -> SQL.query!(Repo, "SHOW transaction_isolation", []).rows end
    assert XY.snapshot(show, false) == [["repeatable read"]]
  end

  # no readings: the parameters do not exist, and nothing is written
  test "takes a load's statements" do
    {:ok, x} = Quantity.new(%{id: -1, datainfo: %{"type" => "double"}}, nil, :number)
    {:ok, y} = Quantity.new(%{id: -2, datainfo: %{"type" => "double"}}, nil, :number)
    {:ok, s} = Quantity.new(%{id: -3, datainfo: %{"type" => "int"}}, nil, :state)
    to = System.os_time(:microsecond)
    from = to - 3_600_000_000

    load = fn ->
      {XY.segment_start(s, to), XY.aligned([y, x], from: from, to: to),
       XY.aligned([y, x], from: from, to: to, pair: {:asof, 1000}), XY.latest(s, from),
       XY.changes(s, from, to), XY.recent(x, from, to, 10)}
    end

    assert XY.snapshot(load, false) == {nil, [], [], nil, [], []}
  end
end
