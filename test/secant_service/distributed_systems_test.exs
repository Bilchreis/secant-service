defmodule SecantService.DistributedSystemsTest do
  @moduledoc "The record of systems spread over several nodes, and of their sessions."
  use SecantService.DataCase, async: true

  import SecantService.Generators

  alias SecantService.DistributedSystems
  alias SecantService.DistributedSystems.{Node, Session, System}
  alias SecantService.SecNodes

  @t0 ~U[2026-12-01 10:00:00.000000Z]
  @t1 ~U[2026-12-02 10:00:00.000000Z]

  defp known(nodes, sessions \\ %{}) do
    %{
      system: "BatteryHotel",
      version: 0,
      description: "hotel",
      nodes:
        Map.new(nodes, fn {name, roles} -> {name, %{address: "h:#{name}", roles: roles}} end),
      sessions: sessions
    }
  end

  defp count(resource), do: Ash.count!(resource)
  defp session(name), do: generate(sec_node(equipment_id: name))

  test "a system comes back as it was stored, and storing it twice changes nothing" do
    a = session("a")
    known = known([{"a", ["hotel.x"]}, {"b", []}], %{a.uuid => @t0})

    assert :ok = DistributedSystems.remember("hotel", known)
    assert :ok = DistributedSystems.remember("Hotel", known([{"c", []}]))
    # the first time a session contributed counts
    assert :ok = DistributedSystems.remember("hotel", %{known | sessions: %{a.uuid => @t1}})

    assert {:ok, loaded, _last} = DistributedSystems.load()
    assert loaded["hotel"] == %{known | sessions: %{}}
    assert Map.keys(loaded["Hotel"].nodes) == ["c"]
    assert [%{contributed_at: @t0}] = Ash.read!(Session)
    assert {count(System), count(Node)} == {2, 3}
  end

  test "what changed is stored, and nodes that no longer belong are gone" do
    :ok = DistributedSystems.remember("hotel", known([{"a", ["hotel.x"]}, {"b", []}]))
    changed = %{known([{"a", ["hotel.y"]}, {"c", []}]) | version: 1}
    :ok = DistributedSystems.remember("hotel", changed)
    assert {:ok, %{"hotel" => ^changed}, _} = DistributedSystems.load()
  end

  test "a session that is gone keeps nothing else from being stored" do
    a = session("a")
    sessions = %{a.uuid => @t0, Ecto.UUID.generate() => @t0}
    assert :ok = DistributedSystems.remember("hotel", known([{"a", []}, {"b", []}], sessions))
    assert [%{sec_node_id: id}] = Ash.read!(Session)
    assert id == a.uuid
  end

  test "deleting a session keeps its node in the system" do
    a = session("a")
    known = known([{"a", []}, {"b", []}], %{a.uuid => @t0})
    :ok = DistributedSystems.remember("hotel", known)
    Ash.destroy!(a)
    assert count(Session) == 0
    assert {:ok, %{"hotel" => %{nodes: %{"a" => _, "b" => _}}}, _} = DistributedSystems.load()
  end

  test "forgetting a node or a system keeps the sessions" do
    a = session("a")

    for root <- ["hotel", "other"],
        do:
          :ok =
            DistributedSystems.remember(
              root,
              known([{"a", []}, {"b", []}], %{a.uuid => @t0})
            )

    assert :ok = DistributedSystems.forget_node("hotel", "a")
    assert {:ok, loaded, _} = DistributedSystems.load()
    assert Map.keys(loaded["hotel"].nodes) == ["b"]
    assert Map.keys(loaded["other"].nodes) == ["a", "b"]

    assert :ok = DistributedSystems.forget("hotel")
    assert {:ok, loaded, _} = DistributedSystems.load()
    assert Map.keys(loaded) == ["other"]
    assert SecNodes.get_sec_node!(a.uuid)
  end

  test "when a node was last recorded comes from its sessions" do
    [a, later, _b] = [session("a"), session("a"), session("b")]

    for {node, until} <- [{a, @t0}, {later, @t1}] do
      SecNodes.record_span!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        started_at: @t0,
        alive_until: until
      })
    end

    known = known([{"a", []}, {"b", []}], %{a.uuid => @t0, later.uuid => @t1})
    :ok = DistributedSystems.remember("hotel", known)
    assert {:ok, _, %{"a" => @t1} = last} = DistributedSystems.load()
    refute is_map_key(last, "b")
  end

  describe "recordings/1" do
    defp record(node, from, until), do: record_span!(node, from, until)

    test "are the spans of its sessions, oldest first, with their node" do
      [a, b, other] = [session("a"), generate(sec_node(equipment_id: "b", port: 7)), session("c")]
      for {node, at} <- [{b, @t1}, {a, @t0}, {other, @t0}], do: record(node, at, @t1)
      :ok = DistributedSystems.remember("hotel", known([{"a", []}]))

      :ok =
        DistributedSystems.remember(
          "hotel",
          known([{"a", []}], %{a.uuid => @t0, b.uuid => @t1})
        )

      assert {:ok, [first, second], 1} = DistributedSystems.recordings("hotel")
      assert %{name: "a", address: "localhost:10800", contributed_at: @t0} = first
      assert %{started_at: @t0, ended_at: @t1, uuid: uuid} = first
      assert uuid == a.uuid
      assert %{name: "b", address: "localhost:7"} = second
    end

    test "and the last ones name a node with a blank equipment id by its address" do
      node = generate(sec_node(equipment_id: "blank", port: 7))
      record(node, @t0, @t1)
      :ok = DistributedSystems.remember("hotel", known([{"a", []}], %{node.uuid => @t0}))
      # refused by the resource, but not by the database
      Repo.update_all(SecNodes.SecNode, set: [equipment_id: ""])

      assert {:ok, [%{name: "localhost:7"}], 1} = DistributedSystems.recordings("hotel")
      assert {:ok, _, %{"localhost:7" => @t1}} = DistributedSystems.load()
    end

    test "leave out a session while it is in the trash" do
      a = session("a")
      record(a, @t0, @t1)
      :ok = DistributedSystems.remember("hotel", known([{"a", []}], %{a.uuid => @t0}))
      a = a |> SecNodes.archive_sec_node!() |> SecNodes.trash_sec_node!()
      assert {:ok, [], 1} = DistributedSystems.recordings("hotel")
      SecNodes.restore_sec_node!(a)
      assert {:ok, [_], 1} = DistributedSystems.recordings("hotel")
    end

    test "of a system that is not remembered" do
      assert DistributedSystems.recordings("hotel") == {:error, :unknown}
    end
  end

  test "roots_of_session/1 names the systems it contributed to, with their number of nodes" do
    [a, b] = [session("a"), session("b")]

    for root <- ["other", "hotel"],
        do: :ok = DistributedSystems.remember(root, known([{"a", []}], %{a.uuid => @t0}))

    assert DistributedSystems.roots_of_session(a.uuid) == [{"hotel", 1}, {"other", 1}]
    assert DistributedSystems.roots_of_session(b.uuid) == []
  end

  test "roles/2 has the role paths of each session, without the other systems" do
    a = declaring("a", %{"hotel" => %{"x" => "dev", "sub" => "part"}, "part" => %{"y" => "dev"}})
    b = declaring("b", %{"other" => %{"z" => "dev"}})
    gone = Ecto.UUID.generate()

    assert DistributedSystems.roles("hotel", [a.uuid, b.uuid, gone]) ==
             %{a.uuid => ["hotel.sub.y", "hotel.x"], b.uuid => []}
  end

  describe "earlier sessions" do
    defp declaring(name, systems) do
      systems =
        Map.new(systems, fn {system, roles} ->
          {system, %{"system" => "BatteryHotel:0", "modules" => roles}}
        end)

      node = generate(sec_node(equipment_id: name, custom_properties: %{"systems" => systems}))
      generate(sec_module(sec_node_id: node.uuid, name: "dev"))
      node
    end

    defp sessions, do: Session |> Ash.read!() |> Map.new(&{&1.sec_node_id, &1.contributed_at})

    test "that declare the system are added with its first record, from when they began" do
      a = declaring("a", %{"hotel" => %{"x" => "dev"}})
      _other_name = declaring("b", %{"Hotel" => %{"x" => "dev"}})
      # there it is only a part of another system
      _part = declaring("c", %{"building" => %{"x" => "hotel"}, "hotel" => %{"y" => "dev"}})
      _none = session("d")

      :ok = DistributedSystems.remember("hotel", known([{"a", []}, {"b", []}]))
      assert sessions() == %{a.uuid => a.inserted_at}
      # which nodes belong to it stays as it is
      assert {:ok, %{"hotel" => %{nodes: nodes}}, _} = DistributedSystems.load()
      assert Map.keys(nodes) == ["a", "b"]
    end

    test "are not looked for again: a node that was kept out stays out" do
      :ok = DistributedSystems.remember("hotel", known([{"a", []}]))
      rival = declaring("rival", %{"hotel" => %{"x" => "dev"}})
      :ok = DistributedSystems.remember("hotel", known([{"a", []}, {"b", []}]))
      assert sessions() == %{}

      # until it is forgotten
      :ok = DistributedSystems.forget("hotel")
      :ok = DistributedSystems.remember("hotel", known([{"a", []}]))
      assert Map.keys(sessions()) == [rival.uuid]
    end

    test "end with the system's beginning, however late its first record is stored" do
      a = declaring("a", %{"hotel" => %{"x" => "dev"}})
      rival = declaring("rival", %{"hotel" => %{"x" => "dev"}})
      assert DateTime.after?(rival.inserted_at, a.inserted_at)

      # a joined first, and the rival came before the database took it
      later = DateTime.add(rival.inserted_at, 1, :hour)
      b = session("b")
      sessions = %{a.uuid => a.inserted_at, b.uuid => later}
      :ok = DistributedSystems.remember("hotel", known([{"a", []}, {"b", []}], sessions))
      assert sessions() == sessions
    end

    test "that cannot be stored leave no record, so that they are tried again" do
      declaring("a", %{"hotel" => %{"x" => "dev"}})
      # fails after the system and the earlier session were inserted
      broken = %{known([{"b", []}]) | nodes: %{"b" => %{address: nil, roles: []}}}
      assert {:error, _} = DistributedSystems.remember("hotel", broken)
      assert {count(System), count(Session)} == {0, 0}
      :ok = DistributedSystems.remember("hotel", known([{"a", []}]))
      assert {count(System), count(Session)} == {1, 1}
    end
  end
end
