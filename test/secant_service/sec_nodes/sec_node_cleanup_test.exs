defmodule SecantService.SecNodes.SecNodeCleanupTest do
  use SecantService.DataCase, async: false

  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  # Cleanup targets archived, non-favourite nodes older than :data_retention_days;
  # purge targets trashed nodes older than :trash_retention_days.
  defp create_node(equipment_id, opts \\ []) do
    updated_at = Keyword.get(opts, :updated_at, DateTime.utc_now())
    state = Keyword.get(opts, :state, :archived)
    favourite = Keyword.get(opts, :favourite, false)

    sec_node(equipment_id: equipment_id, description: "#{equipment_id} test node")
    |> generate()
    |> Ecto.Changeset.change(state: state, favourite: favourite, updated_at: updated_at)
    |> SecantService.Repo.update!()
  end

  defp days_ago(days), do: DateTime.add(DateTime.utc_now(), -days, :day)

  defp retention_days, do: Application.get_env(:secant_service, :data_retention_days, 30)
  defp trash_retention_days, do: Application.get_env(:secant_service, :trash_retention_days, 7)

  defp should_cleanup?(node), do: Ash.load!(node, :should_cleanup).should_cleanup
  defp should_purge?(node), do: Ash.load!(node, :should_purge).should_purge

  describe "should_cleanup calculation" do
    test "is true for archived nodes older than the retention period" do
      old_node = create_node("old_equipment", updated_at: days_ago(retention_days() + 1))
      recent_node = create_node("recent_equipment")
      cutoff = DateTime.add(DateTime.utc_now(), -(retention_days() * 86_400 - 60), :second)

      assert should_cleanup?(old_node)
      refute should_cleanup?(recent_node)
      refute should_cleanup?(create_node("boundary_equipment", updated_at: cutoff))
    end

    test "never cleans up active or favourite nodes, however old" do
      old = days_ago(retention_days() + 1)

      refute should_cleanup?(create_node("active", state: :active, updated_at: old))
      refute should_cleanup?(create_node("favourite", favourite: true, updated_at: old))
    end

    test "respects custom retention days" do
      put_env(:data_retention_days, 7)

      assert should_cleanup?(create_node("ten_days", updated_at: days_ago(10)))
      refute should_cleanup?(create_node("five_days", updated_at: days_ago(5)))
    end
  end

  describe "should_purge calculation" do
    test "is true only for trashed nodes older than the trash retention period" do
      old_trash = days_ago(trash_retention_days() + 1)

      assert should_purge?(create_node("old_trashed", state: :trashed, updated_at: old_trash))
      refute should_purge?(create_node("recent_trashed", state: :trashed))
      refute should_purge?(create_node("old_archived", state: :archived, updated_at: old_trash))
      refute should_purge?(create_node("old_active", state: :active, updated_at: old_trash))
    end

    test "respects custom trash retention days" do
      put_env(:trash_retention_days, 3)

      assert should_purge?(create_node("five_days", state: :trashed, updated_at: days_ago(5)))
      refute should_purge?(create_node("one_day", state: :trashed, updated_at: days_ago(1)))
    end
  end

  describe "AshOban retention triggers" do
    test "cleanup_old_nodes trashes only archived non-favourite nodes past retention" do
      old = days_ago(retention_days() + 5)
      old_1 = create_node("old_1", updated_at: old)
      old_2 = create_node("old_2", updated_at: old)
      fav = create_node("old_fav", favourite: true, updated_at: old)
      recent = create_node("recent")

      AshOban.Test.schedule_and_run_triggers({SecNode, :cleanup_old_nodes})

      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(old_1.uuid)
      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(old_2.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(fav.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(recent.uuid)
    end

    test "purge_trashed_nodes permanently deletes only trashed nodes past trash retention" do
      old_trash = days_ago(trash_retention_days() + 2)
      expired = create_node("expired_trash", state: :trashed, updated_at: old_trash)
      fresh_trash = create_node("fresh_trash", state: :trashed)
      old_archived = create_node("old_archived", state: :archived, updated_at: old_trash)

      AshOban.Test.schedule_and_run_triggers({SecNode, :purge_trashed_nodes})

      assert {:ok, nil} = SecNodes.get_sec_node(expired.uuid, not_found_error?: false)
      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(fresh_trash.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(old_archived.uuid)
    end
  end
end
