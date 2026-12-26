defmodule SecantServiceWeb.RecordedSystemsTest do
  @moduledoc """
  Which systems were recorded, when, and what their recordings open, from the
  database (`SecantService.RecordedSystems`) to the list.
  """
  use SecantService.DataCase, async: false

  alias SecantService.DistributedSystems
  alias SecantService.RecordedSystems, as: Stored
  alias SecantService.SecNodes
  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.TestSystems.{PowerSupply, VectorMagnet}

  @now ~U[2026-03-04 12:00:00.000000Z]

  setup do: put_env(:systems, [PowerSupply, VectorMagnet])

  defp ago(minutes), do: DateTime.add(@now, -minutes, :minute)
  defp ms(at), do: DateTime.to_unix(at, :millisecond)

  defp system(modules, reference \\ "PowerSupply:0"),
    do: %{"system" => reference, "modules" => modules}

  # a session declaring `systems`, recorded in `spans` of `{from, to}` minutes
  # ago; `:open` is alive now, `{:open, minutes}` was then
  defp session(systems, spans \\ [], opts \\ []) do
    node =
      generate(
        sec_node(Keyword.merge([custom_properties: %{"systems" => systems}, host: "h"], opts))
      )

    for {from, to} <- spans do
      case to do
        :open -> record_span!(node, ago(from), nil, alive_until: @now)
        {:open, alive} -> record_span!(node, ago(from), nil, alive_until: ago(alive))
        to -> record_span!(node, ago(from), ago(to))
      end
    end

    node
  end

  defp remember(root, nodes, sessions, opts \\ []) do
    :ok =
      DistributedSystems.remember(root, %{
        system: Keyword.get(opts, :system, "VectorMagnet"),
        version: 0,
        description: nil,
        nodes: Map.new(nodes, &{&1, %{address: "h:1", roles: []}}),
        sessions: Map.new(sessions, &{&1.uuid, ago(10_000)})
      })
  end

  defp list do
    {:ok, stored} = Stored.read()
    RecordedSystems.list(stored, ms(@now))
  end

  defp keys, do: Enum.map(list().systems, & &1.key)
  defp find(key), do: Enum.find(list().systems, &(&1.key == key))
  defp own(node, name), do: find({{:node, node}, name})
  defp uuids(system), do: Enum.map(system.recordings, & &1.uuid)

  # nothing is trashed but finished sessions
  defp trash(node), do: node |> SecNodes.archive_sec_node!() |> SecNodes.trash_sec_node!()

  describe "systems of one node" do
    test "are one row whatever port the node was at, with the reference declared last" do
      old = session(%{"cell" => system(%{}, "Cell:0")}, [{90, 80}], equipment_id: "r", port: 1)
      new = session(%{"cell" => system(%{}, "Cell:1")}, [{50, 40}], equipment_id: "r", port: 2)

      assert %{reference: "Cell:1", nodes: ["r"]} = row = own("r", "cell")
      assert uuids(row) == [new.uuid, old.uuid]
      assert length(list().systems) == 1
    end

    test "are different rows on different equipment, and without an id by address" do
      for {id, port} <- [{"lab_a", 1}, {"lab_b", 2}, {"blank", 3}],
          do: session(%{"gas1" => system(%{})}, [{9, 8}], equipment_id: id, port: port)

      Repo.update_all(from(n in SecNodes.SecNode, where: n.equipment_id == "blank"),
        set: [equipment_id: ""]
      )

      assert Enum.sort(keys()) ==
               [{{:node, "h:3"}, "gas1"}, {{:node, "lab_a"}, "gas1"}, {{:node, "lab_b"}, "gas1"}]
    end

    test "leave out subsystems, but not a system that was top-level in another session" do
      session(%{"gas" => system(%{"a" => "mfc"}), "mfc" => system(%{})}, [], equipment_id: "g")
      assert keys() == [{{:node, "g"}, "gas"}]

      session(%{"mfc" => system(%{})}, [], equipment_id: "g")
      assert [_] = own("g", "mfc").recordings
    end

    test "leave out malformed properties" do
      for systems <- [nil, [], "x", 3, %{"a" => 1}, %{"a" => %{"system" => 1}}, %{}],
          do: session(systems)

      generate(sec_node(custom_properties: nil))
      assert list().systems == []
    end

    test "do not count sessions in the trash until they are restored" do
      node = session(%{"gas1" => system(%{})}, [{9, 8}], equipment_id: "g")
      trashed = trash(node)
      assert keys() == []
      SecNodes.restore_sec_node!(trashed)
      assert uuids(own("g", "gas1")) == [node.uuid]
    end
  end

  describe "distributed systems" do
    setup do
      a = session(hotel("x"), [{600, 500}], equipment_id: "a", port: 1)
      b = session(hotel("y"), [{590, 510}], equipment_id: "b", port: 2)
      c = session(hotel("z"), [{300, 200}], equipment_id: "c", port: 3)
      remember("hotel1", ["a", "b", "c"], [a, b, c])
      %{a: a, b: b, c: c}
    end

    defp hotel(axis) do
      %{
        "hotel1" => system(%{axis => "part"}, "VectorMagnet:0"),
        "part" => system(%{"current" => "dev"})
      }
    end

    test "have one row with their runs, and none with their nodes" do
      assert [%{key: {:distributed, "hotel1"}} = row] = list().systems
      assert row.nodes == ["a", "b", "c"]
      assert row.reference == "VectorMagnet:0"
      assert [%{nodes: ["c"]}, %{nodes: ["a", "b"]} = first] = row.recordings
      assert {first.start, first.stop} == {ms(ago(600)), ms(ago(500))}
    end

    test "leave another system of a contributing node with it" do
      systems = Map.put(hotel("z"), "solo", system(%{}))
      node = session(systems, [{100, 90}], equipment_id: "c", port: 3)
      remember("hotel1", ["a", "b", "c"], [node])

      assert uuids(own("c", "solo")) == [node.uuid]
      assert own("c", "hotel1") == nil
    end

    test "take a session without spans off its node, but it is in no run" do
      node = session(hotel("z"), [], equipment_id: "c", port: 3)
      remember("hotel1", ["a", "b", "c"], [node])
      assert own("c", "hotel1") == nil
      assert length(find({:distributed, "hotel1"}).recordings) == 2
    end

    test "leave a node that was kept out with itself" do
      node = session(hotel("z"), [{100, 90}], equipment_id: "other")
      assert uuids(own("other", "hotel1")) == [node.uuid]
    end

    test "go back to their nodes when forgotten", %{c: c} do
      :ok = DistributedSystems.forget("hotel1")
      assert Enum.sort(keys()) == for(n <- ~w(a b c), do: {{:node, n}, "hotel1"})
      assert uuids(own("c", "hotel1")) == [c.uuid]
    end

    test "stay, last and without recordings, when nothing of them is left", ctx do
      session(%{"old" => system(%{})}, [{90_000, 80_000}], equipment_id: "o")
      trash(ctx.b)
      assert [_, %{nodes: ["a"]}] = find({:distributed, "hotel1"}).recordings

      for node <- [ctx.a, ctx.c], do: trash(node)
      assert [{{:node, "o"}, "old"}, {:distributed, "hotel1"}] = keys()
      assert %{recordings: [], references: []} = find({:distributed, "hotel1"})

      for node <- [ctx.a, ctx.b, ctx.c],
          do: Repo.delete_all(from n in SecNodes.SecNode, where: n.uuid == ^node.uuid)

      assert %{recordings: [], nodes: ["a", "b", "c"]} = find({:distributed, "hotel1"})
    end

    test "have the references of the last run, below their root only", ctx do
      assert [a, b] = Enum.sort(find({:distributed, "hotel1"}).references)

      assert {a, b} ==
               {%{system: "PowerSupply", version: 0}, %{system: "VectorMagnet", version: 0}}

      systems = Map.put(hotel("z"), "solo", system(%{}, "Other:0"))
      node = session(systems, [{100, 90}], equipment_id: "c", port: 3)
      remember("hotel1", ["a", "b", "c"], [node])
      refute %{system: "Other", version: 0} in find({:distributed, "hotel1"}).references
      assert ctx.a.uuid != node.uuid
    end
  end

  describe "when a system was recorded" do
    test "one that still is comes first, however long it runs" do
      session(%{"short" => system(%{})}, [{10, 5}], equipment_id: "s")
      session(%{"long" => system(%{})}, [{30_000, :open}], equipment_id: "l")

      assert [%{name: "long", recordings: [recording]}, %{name: "short"}] = list().systems
      assert %{recording?: true, start: start, stop: stop} = recording
      assert {start, stop} == {ms(ago(30_000)), ms(@now)}
    end

    test "a span that was never closed ends when it was last alive" do
      session(%{"killed" => system(%{})}, [{100, {:open, 60}}], equipment_id: "k")
      session(%{"later" => system(%{})}, [{100, 50}], equipment_id: "l")

      assert [%{name: "later"}, %{name: "killed", recordings: [recording]}] = list().systems
      assert %{recording?: false, stop: stop} = recording
      assert stop == ms(ago(60))
    end

    test "a session of several spans lasts from the first to the last" do
      session(%{"s" => system(%{})}, [{100, 90}, {80, 70}, {60, 50}], equipment_id: "s")
      assert [%{start: start, stop: stop}] = own("s", "s").recordings
      assert {start, stop} == {ms(ago(100)), ms(ago(50))}
    end

    test "an older session that was taken up again is the latest" do
      old = session(%{"s" => system(%{})}, [{100, 90}, {20, :open}], equipment_id: "s")
      new = session(%{"s" => system(%{})}, [{80, 30}], equipment_id: "s")
      assert uuids(own("s", "s")) == [old.uuid, new.uuid]
    end

    test "a session without spans has only its start" do
      session(%{"s" => system(%{})}, [], equipment_id: "s", inserted_at: ago(70))
      assert [%{stop: nil, recording?: false}] = own("s", "s").recordings
    end

    test "a run goes on while any node of it is recorded" do
      a = session(%{"h" => system(%{})}, [{100, :open}], equipment_id: "a", port: 1)
      b = session(%{"h" => system(%{})}, [{90, 80}], equipment_id: "b", port: 2)
      remember("h", ["a", "b"], [a, b])
      assert [%{recording?: true, nodes: ["a", "b"]}] = find({:distributed, "h"}).recordings
    end

    test "equal ones are in natural order" do
      for name <- ~w(gas10 gas9 gas1),
          do: session(%{name => system(%{})}, [{9, 8}], equipment_id: "g")

      assert Enum.map(list().systems, & &1.name) == ~w(gas1 gas9 gas10)
    end
  end

  describe "what a session opens" do
    # systems whose modules exist, `current` with what the view requires
    defp described(systems, modules) do
      node = session(systems, [{9, 8}])

      for {name, parameters} <- modules do
        module = generate(sec_module(sec_node_id: node.uuid, name: name))
        for name <- parameters, do: generate(parameter(module_id: module.id, name: name))
      end

      node
    end

    defp views(node) do
      {:ok, %{} = found} = Stored.descriptions([node.uuid])
      RecordedSystems.views(found[node.uuid])
    end

    @current ~w(value target status)

    test "the system, else its first subsystem with a view, else nothing" do
      node =
        described(
          %{
            "supply" => system(%{"current" => "cur"}),
            "group" => system(%{"b" => "bare", "c" => "nested"}, "Group:0"),
            "bare" => system(%{"current" => "poor"}),
            "nested" => system(%{"current" => "cur"}),
            "alone" => system(%{"current" => "poor"})
          },
          %{"cur" => @current, "poor" => ["value"]}
        )

      views = views(node)
      assert RecordedSystems.target(views, "supply", []) == "supply"
      assert RecordedSystems.target(views, "group", []) == "nested"
      assert RecordedSystems.target(views, "alone", []) == nil

      # as of the whole node
      whole = node.uuid |> SecNodes.get_sec_node!() |> Systems.views()
      assert Map.keys(views.views) == Map.keys(whole)
    end

    test "a subsystem shared with a distributed system goes back when that is forgotten" do
      systems = %{
        "a_part" => system(%{"X" => "shared"}, "Group:0"),
        "b_own" => system(%{"X" => "shared"}, "Group:0"),
        "shared" => system(%{"current" => "cur"})
      }

      views = systems |> described(%{"cur" => @current}) |> views()
      assert RecordedSystems.target(views, "b_own", ["a_part"]) == "shared"
      assert RecordedSystems.target(views, "a_part", ["a_part"]) == nil
      assert RecordedSystems.target(views, "a_part", []) == "shared"
      assert RecordedSystems.target(views, "b_own", []) == nil
    end

    test "a session that is gone, or has no systems, opens nothing" do
      assert Stored.descriptions([Ecto.UUID.generate()]) == {:ok, %{}}
      assert %{views: views} = generate(sec_node()) |> views()
      assert views == %{}
    end
  end

  test "the number of queries does not grow with sessions or distributed systems" do
    fill = fn sessions, distributed ->
      for i <- 1..sessions, do: session(%{"s#{i}" => system(%{"current" => "c"})}, [{9, 8}])

      for i <- 1..distributed do
        node = session(%{"d#{i}" => system(%{})}, [{9, 8}], equipment_id: "d")
        remember("d#{i}", ["d"], [node])
      end

      {%{systems: systems}, list} = count_queries(fn -> list() end)
      uuids = for %{recordings: [%{uuid: uuid} | _]} <- systems, do: uuid
      {{:ok, found}, views} = count_queries(fn -> Stored.descriptions(uuids) end)
      assert map_size(found) == length(uuids)
      {length(systems), list, views}
    end

    assert {4, 3, 4} = fill.(3, 1)
    assert {36, 3, 4} = fill.(30, 3)
  end

  test "an address names a system, whatever is in its name" do
    for key <- [{:distributed, "a&b=c"}, {{:node, "h:1"}, "x y/ü"}] do
      %{query: query} = key |> RecordedSystems.path() |> URI.parse()
      assert query |> URI.decode_query() |> RecordedSystems.key() == key
    end

    for params <- [%{}, %{"node" => "a"}, %{"system" => ["a"]}, %{"system" => "a", "node" => %{}}],
        do: assert(RecordedSystems.key(params) == nil)
  end
end
