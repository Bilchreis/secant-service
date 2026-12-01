defmodule SecantService.SecopCheckTest do
  use ExUnit.Case, async: true

  alias SecantService.NodeFixtures
  alias SecantService.SecopCheck

  defp describe_str(extra \\ %{}) do
    "eq"
    |> NodeFixtures.raw_description(%{"cryo" => ["value"]})
    |> Map.merge(extra)
    |> Jason.encode!()
  end

  test "the reported version selects the check rules" do
    assert {:ok, %{"version" => "1.0", "result" => result}} =
             SecopCheck.run(describe_str(), "v1.0")

    assert result != []
    refute Enum.any?(result, &(&1["message"] == "SECoP Check Crashed"))

    for diag <- result do
      assert diag["severity"] in ["HINT", "WARNING", "ERROR", "CATASTROPHIC"]

      assert Enum.all?(
               diag["ctx"],
               &match?([type, name] when is_binary(type) and is_binary(name), &1)
             )
    end
  end

  test "a version the checker has no rules for is reported, not crashed on" do
    assert {:ok, %{"version" => "9.9", "result" => [%{"severity" => "CATASTROPHIC"} = diag]}} =
             SecopCheck.run(describe_str(), "v9.9")

    assert diag["message"] =~ "no check rules for SECoP version 9.9"
  end

  test "an exception inside the checker is reported, not crashed on" do
    # a JSON list instead of an object makes the checker raise AttributeError
    assert {:ok, %{"result" => [%{"severity" => "CATASTROPHIC", "message" => message}]}} =
             SecopCheck.run("[]", "v1.0")

    assert message =~ "the checker failed: AttributeError"
  end

  test "a remote schemata repository that does not load is transient" do
    describe = describe_str(%{schemata: ["http://127.0.0.1:1/schema/repo.yaml"]})

    assert {:transient, %{"result" => diags}} = SecopCheck.run(describe, "v1.0")
    assert Enum.any?(diags, &(&1["message"] =~ "could not load repository YAML from http://"))
  end

  test "a remote schemata repository that is not there is final, not transient" do
    port = serve_not_found()
    describe = describe_str(%{schemata: ["http://127.0.0.1:#{port}/schema/repo.yaml"]})

    assert {:ok, %{"result" => diags}} = SecopCheck.run(describe, "v1.0")
    assert Enum.any?(diags, &(&1["message"] =~ "404 Client Error"))
  end

  # an HTTP server on a free port that answers every request with 404
  defp serve_not_found do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    start_supervised!({Task, fn -> answer_not_found(listen) end})
    port
  end

  defp answer_not_found(listen) do
    {:ok, socket} = :gen_tcp.accept(listen)
    {:ok, _request} = :gen_tcp.recv(socket, 0)

    :gen_tcp.send(
      socket,
      "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
    )

    :gen_tcp.close(socket)
    answer_not_found(listen)
  end

  test "check_version/1 strips the prefix and falls back to 1.0" do
    assert SecopCheck.check_version("v1.0") == "1.0"
    assert SecopCheck.check_version("V2.0") == "2.0"
    assert SecopCheck.check_version(" 1.1\n") == "1.1"
    assert SecopCheck.check_version("rc2") == "1.0"
    assert SecopCheck.check_version("2019-09-16") == "1.0"
    assert SecopCheck.check_version(nil) == "1.0"
  end
end
