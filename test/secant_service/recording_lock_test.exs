defmodule SecantService.RecordingLockTest do
  @moduledoc """
  Which of several copies of the service may record, with real connections to
  the test database and all times shortened. Each copy is a `RecordingLock`
  with a name of its own.
  """
  use ExUnit.Case, async: true

  import SecantService.NodeFixtures, only: [eventually: 1, eventually: 2]

  alias SecantService.DBProxy
  alias SecantService.RecordingLock
  alias SecantService.Repo

  @moduletag :capture_log

  # in the order and about the proportions of the real ones
  @times [
    interval: 20,
    timeout: 150,
    idle_timeout: 400,
    settle: 250,
    give_up_after: 600,
    take_over_after: 800
  ]

  setup do
    {:ok, key: System.unique_integer([:positive])}
  end

  defp start(name, key, opts \\ []) do
    # what it stored outlives it, as in a crash
    on_exit(fn -> RecordingLock.forget(name) end)
    opts = @times |> Keyword.merge(name: name, key: key) |> Keyword.merge(opts)
    start_supervised!({RecordingLock, opts})
  end

  defp start_behind(proxy, name, key), do: start(name, key, connection: to(proxy))
  defp to(proxy), do: [hostname: "127.0.0.1", port: DBProxy.port(proxy)]
  defp records?(name), do: RecordingLock.may_record?(name)
  defp waits?(name, reason), do: RecordingLock.status(name) == {:waiting, reason}
  defp now, do: System.monotonic_time(:millisecond)

  # the statuses of the copies for `ms`, one per change
  defp watch(names, ms) do
    deadline = now() + ms

    fn -> Enum.map(names, &RecordingLock.status/1) end
    |> Stream.repeatedly()
    |> Stream.take_while(fn _ ->
      Process.sleep(5)
      now() < deadline
    end)
    |> Enum.dedup()
  end

  test "a copy that is alone records without a wait", %{key: key} do
    started = now()
    # longer than the test may take
    start(:alone, key, settle: 60_000, take_over_after: 60_000)
    assert eventually(fn -> records?(:alone) end)
    assert now() - started < 2_000
    # and goes on
    assert watch([:alone], 300) == [[:recording]]
  end

  test "one of two records, the other once it has ended", %{key: key} do
    start(:first, key)
    eventually(fn -> records?(:first) end)
    start(:second, key)
    eventually(fn -> waits?(:second, :other_copy) end)
    assert watch([:first, :second], 900) == [[:recording, {:waiting, :other_copy}]]

    stop_supervised!(:first)
    stopped = now()
    eventually(fn -> records?(:second) end, 5_000)
    # by then a copy that was only cut off would have given up
    assert now() - stopped >= 800
  end

  test "copies on two databases of one server both record", %{key: key} do
    start(:one_lab, key)
    start(:other_lab, key, connection: [database: "postgres"])
    eventually(fn -> records?(:one_lab) and records?(:other_lab) end)
  end

  for failure <- [:away, :silent] do
    test "nothing changes while the database is #{failure} for both", %{key: key} do
      [first, second] = for _ <- 1..2, do: start_supervised!(DBProxy)
      start_behind(first, :first, key)
      eventually(fn -> records?(:first) end)
      start_behind(second, :second, key)
      eventually(fn -> waits?(:second, :other_copy) end)

      for proxy <- [second, first], do: DBProxy.set(proxy, unquote(failure))
      eventually(fn -> waits?(:second, :database) end)
      # longer than any of the times
      assert watch([:first, :second], 1_000) == [[:recording, {:waiting, :database}]]

      for proxy <- [second, first], do: DBProxy.set(proxy, :open)
      eventually(fn -> waits?(:second, :other_copy) end)

      # the first has it again, before the second asks
      assert [:recording] =
               [:first, :second] |> watch(1_200) |> Enum.map(&hd/1) |> Enum.uniq()

      assert waits?(:second, :other_copy)
    end
  end

  test "the first copy keeps the lock when the connections of both are ended", %{key: key} do
    start(:first, key)
    eventually(fn -> records?(:first) end)
    second = start(:second, key)
    eventually(fn -> waits?(:second, :other_copy) end)

    # as a restart of the database does
    {:ok, admin} =
      Repo.config()
      |> Keyword.take([:hostname, :port, :username, :password, :database])
      |> Postgrex.start_link()

    pids =
      for name <- [:first, :second] do
        connection = :sys.get_state(name).connection
        %{rows: [[pid]]} = Postgrex.query!(connection, "SELECT pg_backend_pid()", [])
        pid
      end

    Postgrex.query!(admin, "SELECT pg_terminate_backend(p) FROM unnest($1::int[]) p", [pids])

    eventually(fn ->
      {pid, _since} = :sys.get_state(second).backend || {nil, nil}
      pid not in [nil | pids]
    end)

    statuses = watch([:first, :second], 1_200)
    assert statuses |> Enum.map(&hd/1) |> Enum.uniq() == [:recording]
    refute Enum.any?(statuses, &(List.last(&1) in [:recording, {:waiting, :soon}]))
  end

  test "a copy goes on when its own lost connection still has the lock", %{key: key} do
    proxy = start_supervised!(DBProxy)
    # longer than it would go on with the lock at another copy
    start(:alone, key, connection: to(proxy), idle_timeout: 1_500)
    eventually(fn -> records?(:alone) end)
    assert RecordingLock.confirmed?(:alone)

    DBProxy.set(proxy, :lost)
    # it is refused, by itself
    eventually(fn -> not RecordingLock.confirmed?(:alone) end)
    assert watch([:alone], 1_200) == [[:recording]]
    # and has it again
    eventually(fn -> RecordingLock.confirmed?(:alone) end, 5_000)
    assert records?(:alone)
  end

  test "a copy that was cut off stops once another one has taken over", %{key: key} do
    proxy = start_supervised!(DBProxy)
    start_behind(proxy, :first, key)
    eventually(fn -> records?(:first) end)
    start(:second, key)
    eventually(fn -> waits?(:second, :other_copy) end)

    DBProxy.set(proxy, :silent)
    eventually(fn -> records?(:second) end, 5_000)
    # it does not know, and can't store either
    assert records?(:first)
    refute RecordingLock.confirmed?(:first)

    DBProxy.set(proxy, :open)
    back = now()
    eventually(fn -> waits?(:first, :other_copy) end, 5_000)
    # at once, and not only after the time for a short failure
    assert now() - back < 500
    assert records?(:second)
  end

  test "a copy that loses the lock for a moment stops before the other starts", %{key: key} do
    proxy = start_supervised!(DBProxy)
    start_behind(proxy, :first, key)
    eventually(fn -> records?(:first) end)
    start(:second, key)
    eventually(fn -> waits?(:second, :other_copy) end)

    # the second gets the lock meanwhile
    DBProxy.set(proxy, :away)
    eventually(fn -> waits?(:second, :soon) end)
    DBProxy.set(proxy, :open)

    statuses = watch([:first, :second], 1_500)
    assert List.last(statuses) == [{:waiting, :other_copy}, :recording]
    refute [:recording, :recording] in statuses
  end

  test "a copy that starts without the database records once it is back", %{key: key} do
    proxy = start_supervised!(DBProxy)
    DBProxy.set(proxy, :away)
    start_behind(proxy, :alone, key)
    assert RecordingLock.status(:alone) in [{:waiting, :soon}, {:waiting, :database}]
    eventually(fn -> waits?(:alone, :database) end)

    DBProxy.set(proxy, :open)
    back = now()
    eventually(fn -> records?(:alone) end, 5_000)
    # another copy that was recording would have come first
    assert now() - back >= 250
  end

  test "after a crash it goes on from its last answer", %{key: key} do
    crash = fn name ->
      pid = Process.whereis(name)
      Process.exit(pid, :kill)
      eventually(fn -> Process.whereis(name) not in [nil, pid] end)
    end

    start(:first, key)
    eventually(fn -> records?(:first) end)
    start(:second, key)
    eventually(fn -> waits?(:second, :other_copy) end)

    id = :sys.get_state(:first).id
    crash.(:first)
    crash.(:second)
    # so it knows its own connection
    assert :sys.get_state(:first).id == id
    assert :sys.get_state(:second).seen_other?

    assert [:first, :second] |> watch(300) |> Enum.map(&hd/1) |> Enum.uniq() == [:recording]
    refute records?(:second)
  end
end
