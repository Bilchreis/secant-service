defmodule SecantServiceWeb.Systems.LoadTest do
  @moduledoc """
  One load from start to commit or rollback: generations and broadcasts,
  retiring removed modules a generation late, the time limit, and one load at
  a time.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import SecantServiceWeb.RuntimeSystems
  import SecantService.NodeFixtures, only: [eventually: 1]

  alias SecantService.Topics
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.Load

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup do
    setup_cleanup()
    Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.system_definitions())
    :ok
  end

  # a load the compiler prints errors for
  defp load_quietly(dir, opts \\ []) do
    {result, _stderr} = with_io(:stderr, fn -> load(dir, opts) end)
    result
  end

  defp loaded?(module), do: :code.is_loaded(module) != false

  test "a success raises the generation and broadcasts it", %{tmp_dir: dir} do
    %{definition: definition} = definition(dir)

    assert {:ok, %{generation: 1, definitions: [^definition]}} = load(dir)
    assert_received {:system_definitions, 1}
    assert %{generation: 1, definitions: [^definition]} = Systems.loaded()

    assert {:ok, %{generation: 2}} = load(dir)
    assert_received {:system_definitions, 2}
  end

  test "a failure broadcasts nothing and keeps what was loaded", %{tmp_dir: dir} do
    %{role: role, file: file} = definition(dir)
    assert {:ok, %{generation: 1}} = load(dir)
    assert_received {:system_definitions, 1}
    before = Systems.loaded()

    # the role changes and another file is broken
    write(dir, Path.join(file, "role.ex"), role_source(role, required: ["changed"]))
    write(dir, "broken.ex", "defmodule #{inspect(unique_module())}, do: def(f, do: nope)\n")
    assert {:error, [_ | _]} = load_quietly(dir)

    refute_received {:system_definitions, _}
    assert Systems.loaded() == before
    assert role.required_parameters() == []
  end

  test "a removed module stays loaded for one more generation", %{tmp_dir: dir} do
    keep = unique_module("Keep")
    gone = unique_module("Gone")
    write(dir, "keep.ex", plain(keep, 1))
    path = write(dir, "gone.ex", plain(gone, 1))
    assert {:ok, _} = load(dir)

    File.rm!(path)
    assert {:ok, %{generation: 2}} = load(dir)
    assert loaded?(gone)
    assert Systems.loaded().retired == [gone]

    assert {:ok, %{generation: 3}} = load(dir)
    refute loaded?(gone)
    assert loaded?(keep)
  end

  test "a file that never finishes compiling fails at the time limit", %{tmp_dir: dir} do
    Code.put_compiler_option(:ignore_module_conflict, false)
    hung = unique_module("Hung")
    write(dir, "hung.ex", hang(hung))

    task = Task.async(fn -> Load.run(dir, timeout: 300) end)
    assert_receive {:compiling, compiling, ^hung}, 5_000
    ref = Process.monitor(compiling)

    assert {:error, [%{message: message}]} = Task.await(task)
    assert message =~ "did not finish within 300 ms"
    assert_receive {:DOWN, ^ref, :process, ^compiling, :killed}
    refute Code.get_compiler_option(:ignore_module_conflict)
    refute_received {:system_definitions, _}

    # later changes are still picked up
    File.rm!(Path.join(dir, "hung.ex"))
    %{definition: definition} = definition(dir)
    assert {:ok, %{definitions: [^definition]}} = load(dir)
  end

  test "after the time limit a file compiled meanwhile is back to its old version",
       %{tmp_dir: dir} do
    changed = unique_module("Changed")
    write(dir, "changed.ex", plain(changed, :old))
    assert {:ok, _} = load(dir)

    write(dir, "changed.ex", plain(changed, :new))
    hung = unique_module("Hung")
    write(dir, "hung.ex", hang(hung))

    task = Task.async(fn -> Load.run(dir, timeout: 1_000) end)
    assert_receive {:compiling, _pid, ^hung}, 5_000
    # the changed file is in effect before the time limit
    eventually(fn -> changed.f() == :new end)

    assert {:error, [%{message: message}]} = Task.await(task, 10_000)
    assert message =~ "did not finish"
    assert changed.f() == :old
  end

  test "a role whose file was removed fails the load, also while still loaded",
       %{tmp_dir: dir} do
    %{definition: definition, role: role, file: file} = definition(dir)
    assert {:ok, %{generation: 1}} = load(dir)

    # the definition still names the role; the role's module is still loaded
    File.rm!(Path.join([dir, file, "role.ex"]))
    assert {:error, [%{message: message}]} = load(dir)
    assert message =~ inspect(definition)
    assert message =~ inspect(role)
    assert message =~ "does not exist"

    assert Systems.generation() == 1
    assert role.required_parameters() == []
  end

  test "a call to a helper whose file was removed fails the load, also while still loaded",
       %{tmp_dir: dir} do
    helper = unique_module("Helper")
    user = unique_module("User")
    write(dir, "helper.ex", plain(helper, :helped))
    write(dir, "user.ex", "defmodule #{inspect(user)}, do: def(f, do: #{inspect(helper)}.f())\n")
    assert {:ok, %{generation: 1}} = load(dir)

    File.rm!(Path.join(dir, "helper.ex"))
    assert {:error, [%{message: message, file: "user.ex"}]} = load(dir)
    assert message =~ "#{inspect(user)} calls #{inspect(helper)}"

    assert Systems.generation() == 1
    assert user.f() == :helped
  end

  test "a captured function of a removed helper fails the load too", %{tmp_dir: dir} do
    helper = unique_module("Helper")
    user = unique_module("User")
    write(dir, "helper.ex", plain(helper, :helped))
    write(dir, "user.ex", "defmodule #{inspect(user)}, do: def(f, do: &#{inspect(helper)}.f/0)\n")
    assert {:ok, _} = load(dir)

    File.rm!(Path.join(dir, "helper.ex"))
    assert {:error, [%{message: message, file: "user.ex"}]} = load(dir)
    assert message =~ "#{inspect(user)} calls #{inspect(helper)}"
  end

  test "an apply/3 of a removed helper fails the load too", %{tmp_dir: dir} do
    helper = unique_module("Helper")
    user = unique_module("User")
    write(dir, "helper.ex", plain(helper, :helped))

    write(
      dir,
      "user.ex",
      "defmodule #{inspect(user)}, do: def(f, do: apply(#{inspect(helper)}, :f, []))\n"
    )

    assert {:ok, _} = load(dir)

    File.rm!(Path.join(dir, "helper.ex"))
    assert {:error, [%{message: message, file: "user.ex"}]} = load(dir)
    assert message =~ "#{inspect(user)} calls #{inspect(helper)}"
  end

  test "a second load waits for the running one", %{tmp_dir: dir} do
    first = unique_module("First")
    write(dir, "first/gate.ex", gate(first))
    second = unique_module("Second")
    write(dir, "second/gate.ex", gate(second))

    one = Task.async(fn -> Load.run(Path.join(dir, "first")) end)
    assert_receive {:compiling, first_gate, ^first}, 5_000

    two = Task.async(fn -> Load.run(Path.join(dir, "second")) end)
    refute_receive {:compiling, _, ^second}, 300

    send(first_gate, :go)
    assert {:ok, %{generation: 1}} = Task.await(one)
    assert_receive {:compiling, second_gate, ^second}, 5_000
    send(second_gate, :go)
    assert {:ok, %{generation: 2}} = Task.await(two)
  end
end
