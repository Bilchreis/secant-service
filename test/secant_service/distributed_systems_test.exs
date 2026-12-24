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
end
