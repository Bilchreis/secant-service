defmodule SecantServiceWeb.SystemNavComponentsTest do
  @moduledoc "The rail of systems and the subsystem menu of the live system view, rendered from entries."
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
    doc(&Components.system_rail/1,
      tabs: SystemNav.tabs(entries, address),
      address: address,
      current: current
    )
  end

  defp attr(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  defp id(key), do: Components.dom_id(key)

  describe "system_rail/1" do
    test "links each tab to its target and marks the current one" do
      d = tabs([gas(), mag()], "a:1", "a:1/gas_dosing")

      assert attr(d, "#system-tab-#{id("a:1/gas_dosing")}", "href") == [
               "/systems/a%3A1/gas_dosing"
             ]

      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "href") == ["/systems/b%3A2/mag5t_x"]
      assert attr(d, "#system-tab-#{id("a:1/gas_dosing")}", "aria-current") == ["page"]
      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "aria-current") == []
      assert attr(d, "#system-tab-#{id("b:2/mag5t")}", "data-connected") == ["false"]
      assert LazyHTML.text(d) =~ "Sim Gas Dosing"
      assert LazyHTML.text(d) =~ "a:1"
    end

    test "renders nothing without entries" do
      assert [] |> tabs(nil, nil) |> LazyHTML.to_html() == ""
    end

    test "a tab with one node has no list of nodes" do
      d = tabs([gas()], "a:1", "a:1/gas_dosing")
      assert LazyHTML.query(d, "details") |> Enum.empty?()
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

  describe "system_rail/1 groups" do
    test "the systems of a node are under one heading with its address" do
      other = %{gas() | key: "a:1/reactor", local_name: "reactor", target: "reactor"}
      d = tabs([gas(), mag(), other], "a:1", "a:1/gas_dosing")

      assert [node, magnet] = d |> LazyHTML.query("[data-rail-group]") |> Enum.to_list()
      assert node |> LazyHTML.query("h2") |> LazyHTML.text() =~ ~r/Sim Gas Dosing\s+a:1/
      assert attr(node, "a[id^=system-tab-]", "href") |> length() == 2
      assert magnet |> LazyHTML.query("h2") |> LazyHTML.text() =~ ~r/Magnet\s+b:2/
    end

    test "a distributed system has its number of nodes and no address" do
      hotel = %{gas() | key: "distributed/hotel", address: "distributed", local_name: "hotel"}
      d = tabs([%{hotel | equipment_id: "2 nodes"}], "a:1", nil)

      assert LazyHTML.text(d) =~ "2 nodes"
      refute LazyHTML.text(d) =~ "distributed"
      assert d |> LazyHTML.query("h2") |> Enum.empty?()
    end

    test "the short name is not what a screen reader reads" do
      d = tabs([gas()], "a:1", nil)
      assert d |> LazyHTML.query("[aria-hidden=true]") |> LazyHTML.text() =~ "gd"
      assert d |> LazyHTML.query("a .sr-only") |> LazyHTML.text() =~ "a:1, connected"
    end

    test "the list of nodes keeps its id when another node is shown" do
      up = %{mag() | address: "b:3", key: "b:3/mag5t", online?: true}
      ids = fn address -> attr(tabs([mag(), up], address, nil), "details", "id") end
      assert [_] = ids.("b:2")
      assert ids.("b:2") == ids.("b:3")
    end
  end

  describe "system_rail/1 title" do
    test "names the node the tab opens, and says whether that one is connected" do
      later = ~U[2026-01-01 15:00:00Z]
      down = %{mag() | address: "b:3", key: "b:3/mag5t", disconnected_at: later}
      up = %{down | online?: true, disconnected_at: nil}

      title =
        &attr(tabs([mag(), &1], "b:2", "b:2/mag5t"), "#system-tab-#{id("b:2/mag5t")}", "title")

      assert title.(up) == ["mag5t · Magnet · b:2\nOpen on b:3, which is connected"]
      assert title.(down) == ["mag5t · Magnet · b:2\nOpen on b:3, which is disconnected too"]
    end

    test "says whether all nodes of a distributed system are there" do
      hotel = %{gas() | key: "distributed/hotel", address: "distributed", local_name: "hotel"}
      hotel = %{hotel | target: "hotel", equipment_id: "2 nodes"}
      tab = "#system-tab-#{id("distributed/hotel")}"
      d = tabs([hotel], "a:1", nil)

      assert attr(d, tab, "href") == ["/distributed/hotel"]
      assert attr(d, tab, "title") == ["hotel · 2 nodes\nAll nodes connected"]

      assert attr(tabs([%{hotel | online?: false}], "a:1", nil), tab, "title") ==
               ["hotel · 2 nodes\nNot all nodes are connected"]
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

  defmodule Drawn do
    @moduledoc false
    def thumbnail(0), do: fn _assigns -> {:safe, ~s(<circle class="sv-thumb-fill" />)} end
    def thumbnail(1), do: raise("no such version")
  end

  defmodule Undrawn do
    @moduledoc false
    def versions, do: [0]
  end

  test "a tab has the drawing of its system, and a mark where another has the same" do
    hotel = &%{gas() | key: "a:1/#{&1}", local_name: &1}
    drawn = &(&1 |> hotel.() |> Map.put(:drawing, {Drawn, 0}))
    entries = [drawn.("hotel1"), drawn.("hotel2"), hotel.("other")]
    doc = tabs(entries, "a:1", "a:1/hotel1")

    tab = &"#system-tab-#{id("a:1/" <> &1)} .sv-thumb"
    assert doc |> LazyHTML.query(tab.("hotel2") <> " svg circle") |> Enum.count() == 1
    assert doc |> LazyHTML.query(tab.("hotel2") <> " .sv-rail-mark") |> LazyHTML.text() == "2"
    # without one, letters
    assert doc |> LazyHTML.query(tab.("other") <> " svg") |> Enum.empty?()
    assert doc |> LazyHTML.query(tab.("other")) |> LazyHTML.text() =~ "oth"
  end

  test "systems with a view but no drawing have letters, and no mark on them" do
    hotel = &%{gas() | key: "a:1/#{&1}", local_name: &1}
    plain = &(&1 |> hotel.() |> Map.put(:drawing, {Undrawn, 0}))
    doc = tabs([plain.("hotel1"), plain.("hotel2")], "a:1", "a:1/hotel1")

    assert doc |> LazyHTML.query(".sv-thumb") |> LazyHTML.text() =~ "hot2"
    assert doc |> LazyHTML.query(".sv-rail-mark") |> Enum.empty?()
  end

  test "a drawing that cannot be had leaves the letters" do
    html = render_component(&Components.thumbnail/1, drawing: {Drawn, 1}, name: "hotel1")
    assert html =~ "hot1"
    refute html =~ "<svg"
  end
end
