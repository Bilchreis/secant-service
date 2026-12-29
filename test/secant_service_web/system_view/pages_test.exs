defmodule SecantServiceWeb.SystemView.PagesTest do
  @moduledoc """
  The pages of a view: which a system has, the one on screen, the faults on
  their tabs, and what an update, a fault and a switch send.
  """
  use ExUnit.Case, async: true
  use Phoenix.Component

  import SecantServiceWeb.SystemViewComponents.Pages

  alias Phoenix.LiveView.Diff
  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.Pages
  alias SecantServiceWeb.TestSystems.PowerSupplyPages

  defp page(key, roles \\ []), do: %{key: key, title: key, roles: roles, body: &body/1}
  defp body(assigns), do: ~H"{@sys.location}"

  # a context with `roles` there, each with a status read, and `absent` ones
  defp sys(statuses, absent \\ %{}) do
    %Context{
      modules: Map.new(statuses, fn {role, _} -> {role, %{name: role}} end),
      reads: Map.new(statuses, fn {role, _} -> {role, ["value", "status"]} end),
      values: Map.new(statuses, fn {role, status} -> {{role, "status"}, status} end),
      absent: absent,
      writable?: true
    }
  end

  defp status(color), do: %{stat_color: color, stat_string: to_string(color)}
  defp keys(pages), do: Enum.map(pages, & &1.key)

  test "a view with a body is one page without a key" do
    assert [%{key: nil, title: nil, roles: [], body: body}] = Pages.of(%SystemView{body: &body/1})
    assert is_function(body, 1)

    assert [%{key: "a", roles: []}] =
             Pages.of(%SystemView{pages: [Map.delete(page("a"), :roles)]})

    assert Pages.of(%SystemView{}) == nil
  end

  describe "visible/2 and current/2" do
    test "a page is left out while all of its roles are absent, but not the first" do
      pages = [
        page("first", ["none"]),
        page("plain"),
        page("dev", ["dev"]),
        page("two", ["x", "dev"])
      ]

      absent = %{"none.a" => :optional, "dev.a" => :optional}

      assert keys(Pages.visible(pages, sys(%{"x.b" => status(:idle)}, absent))) ==
               ~w(first plain two)

      assert keys(Pages.visible(pages, sys(%{"dev.a" => status(:idle)}))) ==
               ~w(first plain dev two)

      # nothing there at all
      assert keys(Pages.visible([page("a", ["none"]), page("b", ["dev"])], sys(%{}, absent))) == [
               "a"
             ]
    end

    test "a missing part keeps its page, which says so" do
      for why <- [:expected, {:left, "node_b"}] do
        sys = sys(%{"x" => status(:idle)}, %{"dev.a" => why, "opt" => :optional})
        dev = page("dev", ["dev", "opt"])
        assert keys(Pages.visible([page("first"), dev], sys)) == ~w(first dev)
        assert Pages.missing?(dev, sys)
        refute Pages.missing?(page("dev", ["dev", "x"]), sys)
        refute Pages.missing?(page("first"), sys)
      end
    end

    test "the page asked for, or the first" do
      pages = [page("a"), page("b")]
      assert Pages.current(pages, "b") == "b"
      assert Pages.current(pages, "nope") == "a"
      assert Pages.current(pages, nil) == "a"
    end

    test "an address that names no page asks for none" do
      assert Pages.wanted(%{"page" => "b"}) == "b"
      for params <- [%{}, %{"page" => ""}, %{"page" => ["b"]}], do: refute(Pages.wanted(params))
    end
  end

  describe "faults/2" do
    @pages [%{key: "all", title: "", roles: ["dev", "x"]}, %{key: "none", title: "", roles: []}]

    test "the worst state of the roles of a page, errors first" do
      sys =
        sys(%{
          "dev.m10" => status(:error),
          "dev.m2" => status(:error),
          "dev.a" => status(:warning),
          "x" => status(:busy),
          "device" => status(:error)
        })

      assert Pages.faults(@pages, sys) ==
               %{"all" => %{state: :error, roles: ["dev.m2", "dev.m10", "dev.a"]}}

      assert Pages.faults(@pages, sys(%{"x" => status(:warning)})) ==
               %{"all" => %{state: :warning, roles: ["x"]}}
    end

    test "none for states that are no fault, or without a status" do
      for color <- [:idle, :busy, :disabled, :unknown],
          do: assert(Pages.faults(@pages, sys(%{"x" => status(color)})) == %{})

      assert Pages.faults(@pages, sys(%{"x" => nil})) == %{}
      unread = %{sys(%{"x" => status(:error)}) | reads: %{"x" => ["value"]}}
      assert Pages.faults(@pages, unread) == %{}
    end

    test "a status that cannot be read is an error, one of a node that is off is none" do
      broken = sys(%{"x" => %{error_report: ["CommunicationFailed", "no answer", %{}]}})
      assert %{"all" => %{state: :error, roles: ["x"]}} = Pages.faults(@pages, broken)
      assert Pages.faults(@pages, %{broken | offline: MapSet.new(["x"])}) == %{}
      assert Pages.faults(@pages, %{broken | writable?: false}) == %{}
    end
  end

  describe "what is sent" do
    # as the pages of the service render it
    defp view(assigns) do
      ~H"""
      <.page_tabs pages={@pages} sys={@sys} wanted={@wanted} base="/v" />
      <.view_pages pages={@pages} sys={@sys} wanted={@wanted} />
      """
    end

    defp info("status"), do: %{"type" => "tuple", "members" => []}
    defp info(_name), do: %{"type" => "double"}

    defp supply do
      roles = %{"current" => ~w(value target status), "voltage" => ["value"]}

      modules =
        Map.new(roles, fn {role, names} ->
          parameters = for name <- names, do: %{name: name, datainfo: info(name), readonly: false}
          {role, %{name: role, parameters: parameters, commands: []}}
        end)

      %Context{
        modules: modules,
        reads: roles,
        absent: %{"power" => :expected},
        writable?: true,
        node: %{uuid: "u"},
        values:
          for(
            {role, names} <- roles,
            name <- names,
            into: %{},
            do: {{role, name}, reading(name, 1.0)}
          )
      }
    end

    defp reading("status", {color, text}), do: %{status(color) | stat_string: text}
    defp reading("status", _), do: status(:idle)
    defp reading(name, v), do: %{data_report: [v, %{t: 1.0}], datainfo: info(name)}

    defp put(sys, role, name, value),
      do: %{sys | values: Map.put(sys.values, {role, name}, reading(name, value))}

    # the text sent when `new` follows `old`, and that of the first render
    defp sent(old, new) do
      socket = %Phoenix.LiveView.Socket{}

      {first, prints, components} =
        Diff.render(
          socket,
          view(Map.put(old, :__changed__, nil)),
          Diff.new_fingerprints(),
          Diff.new_components()
        )

      # as LiveView tracks them: the old value of a map, true for others
      changed =
        for {key, value} <- old,
            new[key] != value,
            into: %{},
            do: {key, if(is_map(value), do: value, else: true)}

      {update, _prints, _components} =
        Diff.render(socket, view(Map.put(new, :__changed__, changed)), prints, components)

      {inspect(update, limit: :infinity, printable_limit: :infinity),
       inspect(first, limit: :infinity)}
    end

    setup do
      pages = Pages.of(PowerSupplyPages.view(0))
      # values that nothing else in what is sent looks like
      sys = supply() |> put("current", "value", 1234.5) |> put("voltage", "value", 987.5)
      {:ok, page: %{pages: pages, sys: sys, wanted: nil}}
    end

    test "a value: its widget, and no tab or other page", %{page: page} do
      {update, first} = sent(page, %{page | sys: put(page.sys, "voltage", "value", 42.5)})
      assert first =~ "Voltage"
      assert update =~ "42.5"
      refute update =~ "view-tab"
      refute update =~ "page-counter"
      # what the others show, which a needless update would send again
      assert first =~ "1234.5"
      refute update =~ "1234.5"
      refute update =~ "current"
    end

    test "a fault: its tab and the widget that shows it", %{page: page} do
      {update, _first} =
        sent(page, %{page | sys: put(page.sys, "current", "status", {:error, "broken"})})

      assert update =~ "Error: current"
      # the text of the status, which only its widget has
      assert update =~ "broken"
      refute update =~ "1234.5"
      refute update =~ "987.5"
      refute update =~ "Error: voltage"
      refute update =~ "page-voltage"
      refute update =~ "page-counter"
    end

    test "a fault: not the tab of another that stays", %{page: page} do
      sys = put(page.sys, "voltage", "status", {:warning, "warm"})
      page = %{page | sys: %{sys | reads: Map.put(sys.reads, "voltage", ~w(value status))}}

      {update, first} =
        sent(page, %{page | sys: put(page.sys, "current", "status", {:error, "x"})})

      assert first =~ "Warning: voltage"
      assert update =~ "Error: current"
      refute update =~ "Warning"
      refute update =~ "triangle"
    end

    test "a switch: which page and tab, and no body", %{page: page} do
      {update, _first} = sent(page, %{page | wanted: "voltage"})
      assert update =~ "hidden"
      assert byte_size(update) < 1_000, update
      refute update =~ "1234.5"
      refute update =~ "987.5"
      for id <- ~w(sv-body page-current page-voltage page-counter), do: refute(update =~ id)
    end
  end
end
