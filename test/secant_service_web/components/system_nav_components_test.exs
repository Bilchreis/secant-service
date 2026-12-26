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
      online?: true,
      disconnected_at: nil,
      state: :initialized,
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
      online?: false,
      disconnected_at: ~U[2026-01-01 14:32:00Z],
      state: :disconnected,
      module_count: 1,
      members: [member("b:2", "mag5t", 0, false), member("b:2", "mag5t_x", 1, true)]
    }
  end

  defp doc(fun, assigns), do: fun |> render_component(assigns) |> LazyHTML.from_fragment()

  defp tabs(entries, address, current) do
    doc(&Components.system_tabs/1,
      tabs: SystemNav.tabs(entries, address),
      address: address,
      current: current
    )
  end

  defp attr(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  defp id(key), do: Components.dom_id(key)

  describe "system_tabs/1" do
    test "links each tab to its target and marks the current one" do
      d = tabs([gas(), mag()], "a:1", "a:1/gas_dosing")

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
      assert [] |> tabs(nil, nil) |> LazyHTML.to_html() == ""
    end

    test "a tab with one node has no dropdown" do
      d = tabs([gas()], "a:1", "a:1/gas_dosing")
      assert LazyHTML.query(d, ".dropdown") |> Enum.empty?()
    end

    test "a tab with several nodes opens the connected one and lists all" do
      # on screen: the magnet that is gone; the same one is up on another port
      up = %{mag() | address: "b:3", key: "b:3/mag5t", online?: true, disconnected_at: nil}
      d = tabs([mag(), up], "b:2", "b:2/mag5t")

      tab = "#system-tab-#{id("b:2/mag5t")}"
      assert attr(d, tab, "href") == ["/systems/b%3A3/mag5t_x"]
      assert attr(d, tab, "aria-current") == ["page"]
      assert d |> LazyHTML.query(tab <> " [data-online-hint]") |> LazyHTML.text() =~ "1 online"

      assert attr(d, "[data-member-list] li", "data-address") == ["b:3", "b:2"]
      assert attr(d, "#system-node-#{id("b:2/mag5t")}", "href") == ["/systems/b%3A2/mag5t_x"]
      assert attr(d, "#system-node-#{id("b:2/mag5t")}", "aria-current") == ["true"]
      assert attr(d, "#system-node-#{id("b:3/mag5t")}", "aria-current") == []
    end
  end

  describe "system_tabs/1 title" do
    test "names the node the tab opens, and says whether that one is connected" do
      later = ~U[2026-01-01 15:00:00Z]
      down = %{mag() | address: "b:3", key: "b:3/mag5t", disconnected_at: later}
      up = %{down | online?: true, disconnected_at: nil}

      title =
        &attr(tabs([mag(), &1], "b:2", "b:2/mag5t"), "#system-tab-#{id("b:2/mag5t")}", "title")

      assert title.(up) == ["Open on b:3, which is connected"]
      assert title.(down) == ["Open on b:3, which is disconnected too"]
    end

    test "says whether all nodes of a distributed system are there" do
      hotel = %{gas() | key: "distributed/hotel", address: "distributed", local_name: "hotel"}
      hotel = %{hotel | target: "hotel", equipment_id: "2 nodes"}
      tab = "#system-tab-#{id("distributed/hotel")}"
      d = tabs([hotel], "a:1", nil)

      assert attr(d, tab, "href") == ["/distributed/hotel"]
      assert attr(d, tab, "title") == ["All nodes connected"]

      assert attr(tabs([%{hotel | online?: false}], "a:1", nil), tab, "title") ==
               ["Not all nodes are connected"]
    end
  end

  test "system_icon/1 has the number of nodes, also for screen readers" do
    icon = &doc(fn assigns -> SecantServiceWeb.CoreComponents.system_icon(assigns) end, &1)
    assert attr(icon.(nodes: 3), "[data-nodes]", "title") == ["Spread over 3 nodes"]
    assert [nodes: 3] |> icon.() |> LazyHTML.text() =~ ~r/3\s+nodes/
    assert [nodes: 1] |> icon.() |> LazyHTML.query(".sr-only") |> LazyHTML.text() =~ ~r/node$/
    assert [] |> icon.() |> LazyHTML.query("[data-nodes]") |> Enum.empty?()
    assert [] |> icon.() |> LazyHTML.query(".hero-squares-2x2-micro") |> Enum.count() == 1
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

    test "leads where the page says, with the number of nodes" do
      d =
        doc(&Components.subsystem_menu/1,
          entry: gas(),
          local_name: "gone",
          path: &"/there/#{&1}",
          nodes: 2
        )

      assert attr(d, "a#subsystem-#{id("a:1/mfc_1")}", "href") == ["/there/mfc_1"]
      assert attr(d, "[data-nodes]", "data-nodes") == ["2"]
      assert [label] = attr(d, "[role=button]", "aria-label")
      assert label =~ "spread over 2 nodes"
    end

    test "no menu with fewer than two members with a view" do
      for entry <- [mag(), nil] do
        d = doc(&Components.subsystem_menu/1, entry: entry, local_name: "mag5t_x")
        assert LazyHTML.query(d, "#subsystem-menu") |> Enum.empty?()
      end
    end
  end
end
