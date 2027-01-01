defmodule SecantService.BackoffSupervisorTest do
  use ExUnit.Case, async: true

  alias SecantService.BackoffSupervisor

  # the reports of the crashes
  @moduletag :capture_log

  # A child that tells the test when it starts, and as what
  defp worker(name, opts \\ []) do
    test = self()

    start = fn ->
      send(test, {:started, name, self()})
      if opts[:trap_exit], do: Process.flag(:trap_exit, true)
      :ok
    end

    Supervisor.child_spec({Agent, start}, [id: :worker] ++ Keyword.take(opts, [:shutdown]))
  end

  defp failing(test), do: %{id: :worker, start: {__MODULE__, :fail, [test]}}

  def fail(test) do
    send(test, :tried)
    {:error, :no_luck}
  end

  defp supervise(opts), do: start_supervised!({BackoffSupervisor, opts})

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
  end

  test "starts its child again at once, then after a pause, as another one if told so" do
    supervisor = supervise(child: worker(:first), restart_as: worker(:again), min_pause: 60_000)
    assert_receive {:started, :first, first}
    assert BackoffSupervisor.child(supervisor) == first

    kill(first)
    assert_receive {:started, :again, second}
    assert BackoffSupervisor.child(supervisor) == second

    kill(second)
    assert BackoffSupervisor.child(supervisor) == nil
    refute_received {:started, _, _}
  end

  test "doubles the pauses up to the longest, for a child that can't start either" do
    supervisor = supervise(child: failing(self()), min_pause: 10, max_pause: 25)

    pauses =
      for _ <- 1..5 do
        assert_receive :tried
        :sys.get_state(supervisor).pause
      end

    assert List.last(pauses) == 25
    assert pauses == Enum.sort(pauses)
  end

  test "starts over for a child that ran long enough" do
    supervise(child: worker(:first), min_pause: 60_000, stable_after: 0)

    for _ <- 1..3 do
      assert_receive {:started, :first, pid}
      kill(pid)
    end

    assert_receive {:started, :first, _pid}
  end

  test "is not started for a child that has nothing to do" do
    child = %{id: :worker, start: {Function, :identity, [:ignore]}}
    assert :ignore = BackoffSupervisor.start_link(child: child)
  end

  test "ends its child before itself, and kills it after its shutdown time" do
    for opts <- [[], [trap_exit: true, shutdown: 10], [shutdown: :brutal_kill]] do
      supervise(child: worker(:first, opts))
      assert_receive {:started, :first, pid}
      ref = Process.monitor(pid)
      stop_supervised!(:worker)
      assert_received {:DOWN, ^ref, :process, ^pid, reason}
      assert reason in [:shutdown, :killed]
    end
  end
end
