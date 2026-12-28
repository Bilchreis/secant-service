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

  defp idn(version), do: %SecantClient.IDN{version: version}

  test "the version from *IDN? is stored as reported" do
    assert transform(idn("v1.0")).secop_version == "v1.0"
    assert transform(idn(" v1.1\n")).secop_version == "v1.1"
    assert transform(idn("")).secop_version == nil
    assert transform(nil).secop_version == nil
  end

  test "the ophyd class of the node is generated" do
    SecantService.Generators.put_env(:generate_ophyd_class, true)
    assert transform(nil).ophyd_class =~ ~r/^class \w+\(.*Device.*\):/m
  end

  test "the SECoP check is left to the background job" do
    refute Map.has_key?(transform(idn("v1.0")), :check_result)
  end
end
