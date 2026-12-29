defmodule SecantService.SecNodes.LatestReadingsAtTest do
  @moduledoc """
  The state of a session at a chosen time: each parameter's last reading at
  or before it, with no lower bound, across chunk boundaries; and the
  sessions' spans and first readings the timeline is built from.
  """
  # not async: these readings create chunks of the readings hypertable,
  # which deadlocks with another async test creating chunks at the same time
  use SecantService.DataCase, async: false

  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)

  defp record(parameter, readings) do
    insert_readings!(parameter, Enum.map(readings, fn {value, time} -> {value, at(time)} end))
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

  test "readings of another session are never returned", %{target: target} do
    {_other, other_target} = node_with_parameter(name: "target")
    record(other_target, [{9.0, "2026-03-02T10:00:00Z"}])

    assert SecNodes.latest_readings([target.id], at: at("2026-03-02T11:00:00Z")) == %{}
  end

  describe "with the readings known at another time" do
    # read once without them, and once with those of `known_at`
    defp both(ids, time, known_at) do
      known = {at(known_at), SecNodes.latest_readings(ids, at: at(known_at))}
      with_known = SecNodes.latest_readings(ids, at: at(time), known: known)
      values = &Map.new(&1, fn {id, reading} -> {id, Storage.raw_value(reading)} end)
      assert values.(with_known) == values.(SecNodes.latest_readings(ids, at: at(time)))
      values.(with_known)
    end

    test "the same as without them, forwards, backwards and far apart", context do
      %{target: target, limit: limit} = context
      record(target, [{2.0, "2026-03-01T10:00:00Z"}, {3.0, "2026-03-05T10:00:00Z"}])
      record(limit, [{50.0, "2026-03-04T10:00:00Z"}])
      ids = [target.id, limit.id]

      times =
        for time <- ~w(01T09 01T11 03T09 04T11 05T09 05T11 08T11),
            do: "2026-03-#{time}:00:00Z"

      for time <- times, known_at <- times, do: both(ids, time, known_at)

      assert both(ids, "2026-03-08T11:00:00Z", "2026-03-01T09:00:00Z") ==
               %{target.id => 3.0, limit.id => 50.0}

      assert both(ids, "2026-03-03T11:00:00Z", "2026-03-08T11:00:00Z") == %{target.id => 2.0}
    end

    test "an old reading is not looked for again", %{target: target} do
      record(target, [{2.0, "2026-03-01T10:00:00Z"}])
      known_at = at("2026-03-05T10:00:00Z")
      known = {known_at, SecNodes.latest_readings([target.id], at: known_at)}

      {ref, test_pid} = {make_ref(), self()}
      handler = "latest-readings-#{inspect(ref)}"

      :telemetry.attach(
        handler,
        [:secant_service, :repo, :query],
        fn _event, _measurements, _meta, _ -> send(test_pid, {ref, :query}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      time = at("2026-03-05T10:00:01Z")
      readings = SecNodes.latest_readings([target.id], at: time, known: known)
      assert Storage.raw_value(readings[target.id]) == 2.0
      assert_received {^ref, :query}
      refute_received {^ref, :query}
    end
  end

  test "first readings, and the spans of a session oldest first", %{node: node, target: target} do
    record(target, [{2.0, "2026-03-02T10:00:00Z"}, {3.0, "2026-03-02T09:00:00Z"}])
    assert Storage.raw_value(SecNodes.first_readings([target.id])[target.id]) == 3.0

    for start <- ["2026-03-02T12:00:00Z", "2026-03-02T08:00:00Z"] do
      record_span!(node, at(start), DateTime.add(at(start), 3600))
    end

    assert {:ok, [first, second]} = SecNodes.spans_of_session(node.uuid)
    assert DateTime.compare(first.started_at, second.started_at) == :lt
  end
end
