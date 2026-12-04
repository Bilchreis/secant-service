defmodule SecantServiceWeb.SystemNavComponentsTest do
  @moduledoc "The system tabs and the subsystem menu of the live system view, rendered from entries."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Components

  defp member(address, name, depth, view?),
    do: %{key: SystemNav.key(address, name), local_name: name, depth: depth, view?: view?}

  defp gas do
    %{
      key: "a:1/gas_dosing",
      address: "a:1",
      equipment_id: "sim_gas_dosing",
      local_name: "gas_dosing",
      target: "gas_dosing",
      connected?: true,
      module_count: 3,
      members: [
        member("a:1", "gas_dosing", 0, true),
        member("a:1", "mfcs", 1, false),
        member("a:1", "mfc_1", 2, true)
      ]
    }
  end

  defp mag do
    %{
      key: "b:2/mag5t",
      address: "b:2",
      equipment_id: "magnet",
      local_name: "mag5t",
      target: "mag5t_x",
      connected?: false,
      module_count: 1,
      members: [member("b:2", "mag5t", 0, false), member("b:2", "mag5t_x", 1, true)]
    }
  end

  defp doc(fun, assigns), do: fun |> render_component(assigns) |> LazyHTML.from_fragment()

  defp attr(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  defp id(key), do: Components.dom_id(key)

  describe "system_tabs/1" do
    test "links each tab to its target and marks the current one" do
      d = doc(&Components.system_tabs/1, entries: [gas(), mag()], current: "a:1/gas_dosing")

      assert attr(d, "#system-tab-#{id("a:1/gas_dosing")}", "href") == [
               "/systems/a%3A1/gas_dosing"
             ]

      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "href") == ["/systems/b%3A2/mag5t_x"]
      assert attr(d, "#system-tab-#{id("a:1/gas_dosing")}", "aria-current") == ["page"]
      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "aria-current") == []
      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "data-connected") == ["false"]
      assert LazyHTML.text(d) =~ "Sim Gas Dosing · a:1"
    end

    test "renders nothing without entries" do
      assert doc(&Components.system_tabs/1, entries: [], current: nil) |> LazyHTML.to_html() == ""
    end
  end

  describe "subsystem_menu/1" do
    test "links members with a view, labels the others, marks the system on screen" do
      d = doc(&Components.subsystem_menu/1, entry: gas(), local_name: "mfc_1")

      assert attr(d, "a#subsystem-#{id("a:1/gas_dosing")}", "href") == [
               "/systems/a%3A1/gas_dosing"
             ]

      assert attr(d, "a#subsystem-#{id("a:1/mfc_1")}", "aria-current") == ["page"]
      assert attr(d, "a#subsystem-#{id("a:1/gas_dosing")}", "aria-current") == []
      assert attr(d, "span#subsystem-#{id("a:1/mfcs")}[data-label]", "id") != []
    end

    test "no menu with fewer than two members with a view" do
      for entry <- [mag(), nil] do
        d = doc(&Components.subsystem_menu/1, entry: entry, local_name: "mag5t_x")
        assert LazyHTML.query(d, "#subsystem-menu") |> Enum.empty?()
      end
    end
  end
end
