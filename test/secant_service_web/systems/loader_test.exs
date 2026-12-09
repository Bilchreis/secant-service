defmodule SecantServiceWeb.Systems.LoaderTest do
  @moduledoc """
  When the loader loads: at start, after a change has settled, on reload, and
  not again for a directory that failed unchanged. Also what it logs, what
  `status/0` says, and that a load outlives a killed loader.

  Scanning is driven by sending `:poll`; no timers run.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog
  import SecantServiceWeb.RuntimeSystems, except: [load: 1, load: 2]
  import SecantService.NodeFixtures, only: [eventually: 1]

  alias SecantService.Topics
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.Loader

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup do
    setup_cleanup()
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
    :ok
  end

  defp start_loader(dir, opts \\ []) do
    spec = Supervisor.child_spec({Loader, [dir: dir, poll_ms: false]}, opts)
    start_supervised!(spec)
  end

  # waits until the running load (if any) has ended and the loader has handled its end
  defp await_load do
    case :sys.get_state(Loader) do
      %{task: %Task{pid: pid}} ->
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
        _ = :sys.get_state(Loader)
        await_load()

      _ ->
        :ok
    end
  end

  defp poll do
    send(Loader, :poll)
    _ = :sys.get_state(Loader)
  end

  defp loading?, do: match?(%{task: %Task{}}, :sys.get_state(Loader))

  defp broken(dir),
    do: write(dir, "broken.ex", "defmodule #{inspect(unique_module())}, do: def(f, do: nope)\n")

  describe "at start" do
    test "the first load runs after init has returned", %{tmp_dir: dir} do
      slow = unique_module("Slow")
      write(dir, "slow.ex", gate(slow))

      # init returned although the first load is held at the gate
      start_loader(dir)
      assert_receive {:compiling, gate_pid, ^slow}, 5_000
      send(gate_pid, :go)
      await_load()

      assert %{last: %{outcome: :ok}, generation: 1} = Loader.status()
    end

    test "a broken directory gives a running loader without definitions", %{tmp_dir: dir} do
      broken(dir)
      capture_io(:stderr, fn -> start_loader(dir) |> then(fn _ -> await_load() end) end)

      assert %{last: %{outcome: :error, diagnostics: [_ | _]}, definitions: []} = Loader.status()
      assert Systems.configured() == Systems.discovered()
    end

    test "a missing directory is loaded once it appears", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "later")
      start_loader(dir)
      await_load()
      assert %{last: %{outcome: :error}} = Loader.status()

      %{definition: definition} = definition(dir)
      poll()
      refute loading?()
      poll()
      await_load()
      assert %{last: %{outcome: :ok}, definitions: [^definition]} = Loader.status()
    end
  end

  describe "watching" do
    test "a directory that disappears keeps the definitions, one recreated empty loads empty",
         %{tmp_dir: tmp} do
      dir = Path.join(tmp, "systems")
      %{definition: definition} = definition(dir)
      start_loader(dir)
      await_load()
      assert %{definitions: [^definition]} = Loader.status()

      File.rm_rf!(dir)
      poll()
      poll()
      await_load()
      assert %{last: %{outcome: :error}, definitions: [^definition]} = Loader.status()

      File.mkdir_p!(dir)
      poll()
      poll()
      await_load()
      assert %{last: %{outcome: :ok}, definitions: []} = Loader.status()
    end

    test "a change is loaded on the second scan that sees it", %{tmp_dir: dir} do
      start_loader(dir)
      await_load()
      assert_receive {:system_definitions, 1}

      definition(dir)
      poll()
      refute loading?()
      poll()
      assert loading?()
      await_load()
      assert_receive {:system_definitions, 2}

      # unchanged: nothing more
      poll()
      poll()
      refute loading?()
    end

    test "an edit keeping size and modification time is seen", %{tmp_dir: dir} do
      module = unique_module()
      path = write(dir, "m.ex", plain(module, :aaa))
      {:ok, %{mtime: mtime}} = File.stat(path, time: :posix)
      start_loader(dir)
      await_load()
      assert module.f() == :aaa

      File.write!(path, plain(module, :bbb))
      File.touch!(path, mtime)
      poll()
      poll()
      await_load()
      assert module.f() == :bbb
    end

    test "a failed directory is not loaded or logged again until it changes", %{tmp_dir: dir} do
      broken(dir)

      log =
        capture_log(fn ->
          capture_io(:stderr, fn ->
            start_loader(dir)
            await_load()
            poll()
            poll()
            refute loading?()
          end)
        end)

      assert length(String.split(log, "failed to load")) == 2

      definition(dir)
      poll()
      poll()
      assert loading?()
      capture_io(:stderr, fn -> await_load() end)
    end
  end

  describe "reload/0" do
    test "during a load, a poll and a reload start one more load, which answers the call",
         %{tmp_dir: dir} do
      slow = unique_module("Slow")
      write(dir, "slow.ex", gate(slow))
      start_loader(dir)
      assert_receive {:compiling, gate_pid, ^slow}, 5_000

      poll()
      caller = Task.async(fn -> Loader.reload() end)
      # the call is queued with the loader
      eventually_waiting()

      send(gate_pid, :go)
      assert_receive {:system_definitions, 1}, 5_000

      # one more load, for the reload
      assert_receive {:compiling, gate_pid, ^slow}, 5_000
      send(gate_pid, :go)
      assert Task.await(caller) == {:ok, 2}

      await_load()
      refute_received {:compiling, _, _}
      refute loading?()
    end

    test "returns the diagnostics of a failed load", %{tmp_dir: dir} do
      start_loader(dir)
      await_load()
      broken(dir)

      {result, _} = with_io(:stderr, fn -> Loader.reload() end)
      assert {:error, [%{file: "broken.ex"} | _]} = result
    end
  end

  test "a load outlives a killed loader, and the next loader's load waits for it",
       %{tmp_dir: dir} do
    slow = unique_module("Slow")
    write(dir, "slow.ex", gate(slow))
    # restarted by the test supervisor
    start_loader(dir)
    assert_receive {:compiling, gate_pid, ^slow}, 5_000

    loader = Process.whereis(Loader)
    ref = Process.monitor(loader)
    Process.exit(loader, :kill)
    assert_receive {:DOWN, ^ref, :process, ^loader, :killed}

    # the restarted loader's first load does not compile meanwhile
    refute_receive {:compiling, _, ^slow}, 300

    send(gate_pid, :go)
    assert_receive {:system_definitions, 1}, 5_000
    assert_receive {:compiling, gate_pid, ^slow}, 5_000
    send(gate_pid, :go)
    assert_receive {:system_definitions, 2}, 5_000
  end

  test "a killed loader's failing load still rolls back", %{tmp_dir: dir} do
    changed = unique_module("Changed")
    write(dir, "changed.ex", plain(changed, :old))
    start_loader(dir, restart: :temporary)
    await_load()

    write(dir, "changed.ex", plain(changed, :new))
    slow = unique_module("Slow")
    write(dir, "slow.ex", gate(slow, :x, true))

    capture_io(:stderr, fn ->
      task = Task.async(fn -> catch_exit(Loader.reload()) end)
      assert_receive {:compiling, gate_pid, ^slow}, 5_000
      # the changed file is in effect while the other one waits
      eventually(fn -> changed.f() == :new end)

      Process.exit(Process.whereis(Loader), :kill)
      Task.await(task)

      send(gate_pid, :go)
      # the load process ends on its own
      wait_for_load_process()
    end)

    assert changed.f() == :old
    assert Systems.generation() == 1
  end

  describe "logging" do
    test "a failed load logs file, line and message once", %{tmp_dir: dir} do
      write(
        dir,
        "sub/bad.ex",
        "defmodule #{inspect(unique_module())} do\n  def f, do: nope\nend\n"
      )

      log =
        capture_log(fn ->
          capture_io(:stderr, fn ->
            start_loader(dir)
            await_load()
          end)
        end)

      assert log =~ "[error]"
      assert log =~ "sub/bad.ex:2:"
      assert log =~ ~s(undefined variable "nope")
    end
  end

  test "a crash-looping loader ends its supervisor, not the parent", %{tmp_dir: dir} do
    children = [
      %{id: :sibling, start: {Agent, :start_link, [fn -> :alive end]}},
      Loader.supervisor_spec(dir: dir, poll_ms: false)
    ]

    root =
      start_supervised!(%{
        id: :root,
        type: :supervisor,
        start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]}
      })

    loader_supervisor = Process.whereis(SecantServiceWeb.Systems.LoaderSupervisor)
    supervisor_ref = Process.monitor(loader_supervisor)

    for _ <- 1..4 do
      [{Loader, loader, _, _}] = Supervisor.which_children(loader_supervisor)
      ref = Process.monitor(loader)
      Process.exit(loader, :kill)
      assert_receive {:DOWN, ^ref, :process, ^loader, :killed}
    end

    assert_receive {:DOWN, ^supervisor_ref, :process, ^loader_supervisor, :shutdown}

    assert [{:sibling, sibling, _, _}] = Supervisor.which_children(root)
    assert Agent.get(sibling, & &1) == :alive
    assert %{last: :unknown, generation: _} = Loader.status()
  end

  test "status/0 with the loader running and stopped", %{tmp_dir: dir} do
    %{definition: definition} = definition(dir)
    start_loader(dir)
    await_load()

    assert %{
             dir: ^dir,
             generation: 1,
             definitions: [^definition],
             last: %{outcome: :ok, diagnostics: [], at: %DateTime{}}
           } = Loader.status()

    stop_supervised!(Loader)
    assert %{generation: 1, definitions: [^definition], last: :unknown} = Loader.status()
  end

  defp eventually_waiting do
    eventually(fn -> match?(%{waiting: [_]}, :sys.get_state(Loader)) end)
  end

  defp wait_for_load_process do
    case Process.whereis(SecantServiceWeb.Systems.Load) do
      nil ->
        :ok

      pid ->
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
        wait_for_load_process()
    end
  end
end
