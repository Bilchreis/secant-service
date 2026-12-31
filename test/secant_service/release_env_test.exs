defmodule SecantService.ReleaseEnvTest do
  @moduledoc "Reads `rel/env.sh.eex` the way `bin/secant_service` does."
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @names ~w(RELEASE_NODE RELEASE_COOKIE ERL_EPMD_ADDRESS ELIXIR_ERL_OPTIONS)
  @unset for name <- ["RELEASE_DISTRIBUTION", "SECRET_KEY_BASE" | @names], do: {name, nil}

  defp env(dir, env) do
    path = Path.join(dir, "env.sh")
    File.write!(path, EEx.eval_file("rel/env.sh.eex"))
    print = Enum.map_join(@names, "\n", &~s(echo "#{&1}=${#{&1}-unset}"))

    {output, 0} =
      System.cmd("sh", ["-ec", ". #{path}\n#{print}"],
        env: @unset ++ [{"RELEASE_NAME", "secant_service"} | env],
        stderr_to_stdout: true
      )

    output
    |> String.split("\n", trim: true)
    |> Map.new(&List.to_tuple(String.split(&1, "=", parts: 2)))
  end

  test "remote access stays on the loopback interface", %{tmp_dir: dir} do
    env = env(dir, [])
    assert env["RELEASE_NODE"] == "secant_service@localhost"
    assert env["ERL_EPMD_ADDRESS"] == "127.0.0.1"
    assert env["ELIXIR_ERL_OPTIONS"] =~ "-kernel inet_dist_use_interface {127,0,0,1}"
  end

  test "options of the operator are kept", %{tmp_dir: dir} do
    env = env(dir, [{"ELIXIR_ERL_OPTIONS", "+S 2:2"}, {"RELEASE_NODE", "other@localhost"}])
    assert env["RELEASE_NODE"] == "other@localhost"
    assert env["ELIXIR_ERL_OPTIONS"] =~ ~r/^\+S 2:2 -kernel/
  end

  test "services on several machines can be connected on request", %{tmp_dir: dir} do
    env = env(dir, [{"RELEASE_DISTRIBUTION", "name"}])
    assert env["RELEASE_NODE"] == "unset"
    assert env["ERL_EPMD_ADDRESS"] == "unset"
    assert env["ELIXIR_ERL_OPTIONS"] == "unset"
  end

  test "each installation has a cookie of its own, the same for every command", %{tmp_dir: dir} do
    cookie = &env(dir, [{"SECRET_KEY_BASE", &1}])["RELEASE_COOKIE"]
    assert cookie.("one") =~ ~r/^[0-9a-f]{64}$/
    assert cookie.("one") == cookie.("one")
    refute cookie.("one") == cookie.("two")
  end

  test "a cookie that is set is used, and without a secret the one of the release",
       %{tmp_dir: dir} do
    set = env(dir, [{"SECRET_KEY_BASE", "one"}, {"RELEASE_COOKIE", "mine"}])
    assert set["RELEASE_COOKIE"] == "mine"
    assert env(dir, [])["RELEASE_COOKIE"] == "unset"
  end
end
