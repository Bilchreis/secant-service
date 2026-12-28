defmodule SecantService.VisibilityTest do
  use ExUnit.Case, async: true

  import SecantService.Visibility

  test "the words of SECoP 1 and the letters of SECoP 2" do
    for v <- ["advanced", "expert", "ww-", "w--", "rr-", "wr-"], do: assert(advanced?(v))
    for v <- [nil, "", "user", "www", "wwr", "---x", 7], do: refute(advanced?(v))
    assert advanced?(%{visibility: "expert"})
  end
end
