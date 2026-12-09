defmodule SecantService.SecNodes.ModuleOriginTest do
  use ExUnit.Case, async: true

  alias SecantService.DescribeMessageTransformer
  alias SecantService.SecNodes.Module

  defp module(custom_properties), do: %{custom_properties: custom_properties}

  test "a declared origin makes a proxy module" do
    module = module(%{"_origin" => %{"equipment_id" => "rack1", "module" => "cryo"}})

    assert Module.origin(module) == %{equipment_id: "rack1", module: "cryo"}
  end

  test "atom keys, as before the description is stored, are read too" do
    module = module(%{_origin: %{equipment_id: "rack1", module: "cryo"}})

    assert Module.origin(module) == %{equipment_id: "rack1", module: "cryo"}
  end

  test "a frappy proxy without the property is not a proxy module" do
    module = %{implementation: "frappy.proxy.Cryostat_", custom_properties: %{}}

    assert Module.origin(module) == nil
  end

  test "a malformed origin is not a proxy module" do
    for origin <- [
          "rack1:cryo",
          %{"equipment_id" => "rack1"},
          %{"equipment_id" => "", "module" => "cryo"},
          %{"equipment_id" => "rack1", "module" => ""},
          %{"equipment_id" => "rack1", "module" => 3},
          nil
        ] do
      assert Module.origin(module(%{"_origin" => origin})) == nil, inspect(origin)
    end

    assert Module.origin(module(nil)) == nil
  end

  test "the described property reaches the module's custom properties" do
    raw =
      put_in(
        SecantService.NodeFixtures.raw_description("eq", %{"cryo_p" => ["value"]}),
        [:modules, :cryo_p, :_origin],
        %{equipment_id: "rack1", module: "cryo"}
      )

    state = SecantService.NodeFixtures.node_state({~c"127.0.0.1", 1}, raw)
    [module] = DescribeMessageTransformer.transform(state).modules

    assert Module.origin(module) == %{equipment_id: "rack1", module: "cryo"}
  end
end
