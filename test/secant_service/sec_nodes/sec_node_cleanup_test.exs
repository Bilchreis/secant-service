defmodule SecantService.SecNodes.SecNodeCleanupTest do
  use SecantService.DataCase, async: false

  alias SecantService.SecNodes
  alias SecantService.SecNodes.SecNode

  # Cleanup targets archived, non-favourite nodes past :data_retention_days;
  # purge targets trashed nodes past :trash_retention_days.
  defp create_node(equipment_id, opts \\ []) do
    retention_started_at = Keyword.get(opts, :retention_started_at, DateTime.utc_now())
    state = Keyword.get(opts, :state, :archived)
    favourite = Keyword.get(opts, :favourite, false)

    sec_node(equipment_id: equipment_id, description: "#{equipment_id} test node")
    |> generate()
    |> Ecto.Changeset.change(
      state: state,
      favourite: favourite,
      retention_started_at: retention_started_at
    )
    |> SecantService.Repo.update!()
  end

  defp days_ago(days), do: DateTime.add(DateTime.utc_now(), -days, :day)

  defp retention_days, do: Application.get_env(:secant_service, :data_retention_days, 30)
  defp trash_retention_days, do: Application.get_env(:secant_service, :trash_retention_days, 7)

  defp should_cleanup?(node), do: Ash.load!(node, :should_cleanup).should_cleanup
  defp should_purge?(node), do: Ash.load!(node, :should_purge).should_purge

  describe "should_cleanup calculation" do
    test "is true for archived nodes older than the retention period" do
      old_node =
        create_node("old_equipment", retention_started_at: days_ago(retention_days() + 1))

      recent_node = create_node("recent_equipment")
      cutoff = DateTime.add(DateTime.utc_now(), -(retention_days() * 86_400 - 60), :second)

      assert should_cleanup?(old_node)
      refute should_cleanup?(recent_node)
      refute should_cleanup?(create_node("boundary_equipment", retention_started_at: cutoff))
    end

    test "never cleans up active or favourite nodes, however old" do
      old = days_ago(retention_days() + 1)

      refute should_cleanup?(create_node("active", state: :active, retention_started_at: old))
      refute should_cleanup?(create_node("favourite", favourite: true, retention_started_at: old))
    end

    test "respects custom retention days" do
      put_env(:data_retention_days, 7)

      assert should_cleanup?(create_node("ten_days", retention_started_at: days_ago(10)))
      refute should_cleanup?(create_node("five_days", retention_started_at: days_ago(5)))
    end
  end

  describe "should_purge calculation" do
    test "is true only for trashed nodes older than the trash retention period" do
      old_trash = days_ago(trash_retention_days() + 1)

      assert should_purge?(
               create_node("old_trashed", state: :trashed, retention_started_at: old_trash)
             )

      refute should_purge?(create_node("recent_trashed", state: :trashed))

      refute should_purge?(
               create_node("old_archived", state: :archived, retention_started_at: old_trash)
             )

      refute should_purge?(
               create_node("old_active", state: :active, retention_started_at: old_trash)
             )
    end

    test "respects custom trash retention days" do
      put_env(:trash_retention_days, 3)

      assert should_purge?(
               create_node("five_days", state: :trashed, retention_started_at: days_ago(5))
             )

      refute should_purge?(
               create_node("one_day", state: :trashed, retention_started_at: days_ago(1))
             )
    end
  end

  describe "the retention period" do
    test "goes on when background work writes to the session" do
      for state <- [:archived, :trashed],
          action <- [:finish_secop_check, :finish_resolve_schemata, :refresh_storage] do
        node =
          create_node("old", state: state, retention_started_at: days_ago(retention_days() + 1))

        node = Ash.update!(node, %{}, action: action)

        assert should_cleanup?(node) or should_purge?(node), "#{action} on a #{state} session"
      end
    end

    test "counts from the end of the recording, not from its storage count" do
      node =
        create_node("old",
          state: :processed,
          retention_started_at: days_ago(retention_days() + 1)
        )

      assert node |> Ash.update!(%{}, action: :finish_archiving) |> should_cleanup?()
    end

    test "starts again when a session ends, is trashed, restored or reactivated" do
      old = days_ago(retention_days() + 1)

      for {state, transition} <- [
            active: &SecNodes.archive_sec_node!/1,
            archived: &SecNodes.trash_sec_node!/1,
            trashed: &SecNodes.restore_sec_node!/1,
            trashed: &SecNodes.reactivate_sec_node!/1
          ] do
        node = transition.(create_node("old", state: state, retention_started_at: old))

        assert DateTime.diff(DateTime.utc_now(), node.retention_started_at) < 60
      end
    end

    test "starts again when a favourite loses its star" do
      node =
        create_node("old_fav",
          favourite: true,
          retention_started_at: days_ago(retention_days() + 1)
        )

      refute node |> SecNodes.toggle_sec_node_favourite!() |> should_cleanup?()
    end
  end

  describe "AshOban retention triggers" do
    test "cleanup_old_nodes trashes only archived non-favourite nodes past retention" do
      old = days_ago(retention_days() + 5)
      old_1 = create_node("old_1", retention_started_at: old)
      old_2 = create_node("old_2", retention_started_at: old)
      fav = create_node("old_fav", favourite: true, retention_started_at: old)
      recent = create_node("recent")

      AshOban.Test.schedule_and_run_triggers({SecNode, :cleanup_old_nodes})

      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(old_1.uuid)
      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(old_2.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(fav.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(recent.uuid)
    end

    test "purge_trashed_nodes permanently deletes only trashed nodes past trash retention" do
      old_trash = days_ago(trash_retention_days() + 2)
      expired = create_node("expired_trash", state: :trashed, retention_started_at: old_trash)
      fresh_trash = create_node("fresh_trash", state: :trashed)

      old_archived =
        create_node("old_archived", state: :archived, retention_started_at: old_trash)

      AshOban.Test.schedule_and_run_triggers({SecNode, :purge_trashed_nodes})

      assert {:ok, nil} = SecNodes.get_sec_node(expired.uuid, not_found_error?: false)
      assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(fresh_trash.uuid)
      assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(old_archived.uuid)
    end
  end
end
