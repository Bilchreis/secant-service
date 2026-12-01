defmodule SecantService.DescribeMessageTransformerTest do
  use ExUnit.Case, async: true

  alias SecantService.DescribeMessageTransformer
  alias SecantService.NodeFixtures

  defp transform(idn) do
    raw = NodeFixtures.raw_description("eq", %{"cryo" => ["value"]})

    {~c"127.0.0.1", 1}
    |> NodeFixtures.node_state(raw)
    |> Map.put(:idn, idn)
    |> DescribeMessageTransformer.transform()
  end

  defp idn(version),
    do: %SecantClient.IDN{
      manufacturer: "ISSE",
      product: "SECoP",
      draft_date: "V2019-09-16",
      version: version
    }

  test "the reported version is stored and selects the check rules" do
    node = transform(idn("v1.0"))

    assert node.secop_version == "v1.0"
    assert %{"version" => "1.0", "result" => result} = node.check_result
    assert is_list(result)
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
    node = transform(idn("v9.9"))

    assert node.secop_version == "v9.9"

    assert %{"version" => "9.9", "result" => [%{"severity" => "CATASTROPHIC", "message" => msg}]} =
             node.check_result

    assert msg =~ "no check rules for SECoP version 9.9"
  end

  # the ophyd class generation logs its own failure on the same input
  @tag :capture_log
  test "an exception inside the checker is reported, not crashed on" do
    raw = NodeFixtures.raw_description("eq", %{"cryo" => ["value"]})

    # a JSON list instead of an object makes the checker raise AttributeError
    node =
      {~c"127.0.0.1", 1}
      |> NodeFixtures.node_state(raw)
      |> Map.merge(%{idn: idn("v1.0"), raw_description: [raw]})
      |> DescribeMessageTransformer.transform()

    assert %{"result" => [%{"severity" => "CATASTROPHIC", "message" => msg}]} =
             node.check_result

    assert msg =~ "the checker failed: AttributeError"
  end

  test "a node without a usable version is checked against 1.0" do
    assert %{secop_version: nil, check_result: %{"version" => "1.0"}} = transform(nil)
    assert %{secop_version: "rc2", check_result: %{"version" => "1.0"}} = transform(idn(" rc2\n"))
  end

  test "check_version/1 strips the prefix" do
    assert DescribeMessageTransformer.check_version("V2.0") == "2.0"
    assert DescribeMessageTransformer.check_version("1.1") == "1.1"
    assert DescribeMessageTransformer.check_version("2019-09-16") == "1.0"
  end
end
