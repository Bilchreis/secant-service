defmodule SecantService.PlotDB.XYSnapshotTest do
  @moduledoc """
  A load's statements share one snapshot: outside the tests' sandbox, which
  holds every connection in a transaction of its own.
  """
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL
  alias SecantService.PlotDB.XY
  alias SecantService.Repo

  test "runs in a repeatable-read transaction" do
    :ok = SQL.Sandbox.checkout(Repo, sandbox: false)
    on_exit(fn -> SQL.Sandbox.checkin(Repo) end)

    show = fn -> SQL.query!(Repo, "SHOW transaction_isolation", []).rows end
    assert XY.snapshot(show, false) == [["repeatable read"]]
  end
end
