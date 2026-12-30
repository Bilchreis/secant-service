defmodule SecantServiceWeb.DashboardComponentsTest do
  use ExUnit.Case, async: true

  alias SecantService.SecNodes.Module
  alias SecantServiceWeb.DashboardComponents

  defp module(name, group \\ nil, opts \\ []) do
    %Module{
      name: name,
      group: group,
      interface_classes: opts[:classes] || ["Readable"],
      custom_properties: opts[:properties] || %{}
    }
  end

  # `[{label, names of the controllers, names of the others}]`
  defp cards(modules) do
    for {label, controllers, others} <- DashboardComponents.group_cards(modules),
        do: {label, Enum.map(controllers, & &1.name), Enum.map(others, & &1.name)}
  end

  test "cards are ordered by group and name, those without a group last" do
    modules = [
      module("pump"),
      module("lamp", "optics"),
      module("valve", "cryo_stage"),
      module("heater", "cryo_stage")
    ]

    assert cards(modules) == [
             {"Cryo Stage", [], ["heater", "valve"]},
             {"Optics", [], ["lamp"]},
             {"Ungrouped", [], ["pump"]}
           ]
  end

  test "channels have no card of their own, whatever their group" do
    controller =
      module("scan", "detectors",
        classes: ["AcquisitionController"],
        properties: %{"acquisition_channels" => %{"t" => "timer"}}
      )

    modules = [module("camera", "detectors"), controller, module("timer", "clocks")]
    assert cards(modules) == [{"Detectors", ["scan"], ["camera"]}]
  end

  test "without groups all cards are together, without a label" do
    assert cards([module("pump"), module("heater")]) == [{nil, [], ["heater", "pump"]}]
    assert cards([]) == []
  end
end
