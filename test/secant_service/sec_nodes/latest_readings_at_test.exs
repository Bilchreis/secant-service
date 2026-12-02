defmodule SecantService.SecNodes.LatestReadingsAtTest do
  @moduledoc """
  The state of a session at a chosen time: each parameter's last reading at
  or before it, with no lower bound, across chunk boundaries; and the
  sessions' spans and first readings the timeline is built from.
  """
  use SecantService.DataCase, async: false

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)

  defp record(parameter, readings) do
    rows = for {value, time} <- readings, do: Storage.to_row(value, parameter, at(time), %{})
    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)
  end

  setup do
    {node, target} = node_with_parameter(name: "target")
    module_id = target.module_id
    limit = generate(parameter(name: "voltage_limit", module_id: module_id))
    %{node: node, target: target, limit: limit}
  end

  test "a value set before the chosen time", %{target: target} do
    record(target, [{2.0, "2026-03-02T10:00:00Z"}, {3.0, "2026-03-02T10:05:00Z"}])

    assert %{} = readings = SecNodes.latest_readings([target.id], at: at("2026-03-02T10:03:00Z"))
    assert Storage.raw_value(readings[target.id]) == 2.0

    assert Storage.raw_value(
             SecNodes.latest_readings([target.id], at: at("2026-03-02T10:05:00Z"))[target.id]
           ) == 3.0
  end

  test "walks back into an earlier day's chunk", %{target: target} do
    record(target, [{2.0, "2026-03-01T10:00:00Z"}])

    readings = SecNodes.latest_readings([target.id], at: at("2026-03-03T12:00:00Z"))
    assert Storage.raw_value(readings[target.id]) == 2.0
  end

  test "nothing recorded yet", %{target: target, limit: limit} do
    record(target, [{2.0, "2026-03-02T10:00:00Z"}])
    record(limit, [{50.0, "2026-03-02T11:00:00Z"}])

    readings = SecNodes.latest_readings([target.id, limit.id], at: at("2026-03-02T10:30:00Z"))
    assert Map.keys(readings) == [target.id]
  end

  test "a reading stamped before the session's recording started", %{node: node, target: target} do
    # the node reported `target` with the time of its last change, before
    # the first span
    record(target, [{2.0, "2026-03-01T23:58:00Z"}])

    {:ok, _} =
      SecNodes.record_span(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        started_at: at("2026-03-02T00:00:00Z"),
        alive_until: at("2026-03-02T01:00:00Z"),
        ended_at: at("2026-03-02T01:00:00Z"),
        end_reason: :stopped
      })

    readings = SecNodes.latest_readings([target.id], at: at("2026-03-02T00:00:00Z"))
    assert Storage.raw_value(readings[target.id]) == 2.0
  end

  test "sub-millisecond time stamps are found by the end of their millisecond", %{target: target} do
    record(target, [{2.0, "2026-03-02T10:00:00.000500Z"}])

    end_of_ms = DateTime.add(at("2026-03-02T10:00:00.000Z"), 999, :microsecond)
    assert %{} = readings = SecNodes.latest_readings([target.id], at: end_of_ms)
    assert Map.has_key?(readings, target.id)
  end

  test "readings of another session are never returned", %{target: target} do
    {_other, other_target} = node_with_parameter(name: "target")
    record(other_target, [{9.0, "2026-03-02T10:00:00Z"}])

    assert SecNodes.latest_readings([target.id], at: at("2026-03-02T11:00:00Z")) == %{}
  end

  test "first readings, and the spans of a session oldest first", %{node: node, target: target} do
    record(target, [{2.0, "2026-03-02T10:00:00Z"}, {3.0, "2026-03-02T09:00:00Z"}])
    assert Storage.raw_value(SecNodes.first_readings([target.id])[target.id]) == 3.0

    for start <- ["2026-03-02T12:00:00Z", "2026-03-02T08:00:00Z"] do
      {:ok, _} =
        SecNodes.record_span(%{
          id: Ecto.UUID.generate(),
          sec_node_id: node.uuid,
          started_at: at(start),
          alive_until: DateTime.add(at(start), 3600),
          ended_at: DateTime.add(at(start), 3600),
          end_reason: :stopped
        })
    end

    assert {:ok, [first, second]} = SecNodes.spans_of_session(node.uuid)
    assert DateTime.compare(first.started_at, second.started_at) == :lt
  end
end
