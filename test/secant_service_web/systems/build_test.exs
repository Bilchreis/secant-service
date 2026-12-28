defmodule SecantServiceWeb.Systems.BuildTest do
  @moduledoc """
  Building a definitions directory: what is read, the checks before and after
  compiling, the contract check, and rolling back a load that did not
  succeed.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import SecantServiceWeb.RuntimeSystems, except: [load: 1, load: 2]
  import SecantService.NodeFixtures, only: [eventually: 1]

  alias SecantServiceWeb.Systems.Build

  @moduletag :tmp_dir

  setup do
    setup_cleanup()
  end

  # loads `dir`, reporting names to the test process as {:reported, names}
  defp load(dir) do
    test = self()
    Build.load(dir, &send(test, {:reported, &1}))
  end

  # a load the compiler prints errors or warnings for
  defp load_failing(dir) do
    {result, _stderr} = with_io(:stderr, fn -> load(dir) end)
    result
  end

  # drops the reports of an earlier load
  defp flush_reported do
    receive do
      {:reported, _} -> flush_reported()
    after
      0 -> :ok
    end
  end

  defp loaded?(module), do: :code.is_loaded(module) != false

  defp messages(diagnostics), do: Enum.map_join(diagnostics, "\n", & &1.message)

  describe "load/2" do
    test "loads .ex files in subdirectories and ignores other files", %{tmp_dir: dir} do
      %{definition: definition, role: role} = definition(dir)
      script = unique_module("Script")
      write(dir, "check.exs", plain(script, 1))
      write(dir, "notes.md", "defmodule #{inspect(unique_module())} do end")
      hidden = unique_module("Hidden")
      write(dir, ".git/hooks/x.ex", plain(hidden, 1))

      assert {:ok, build} = load(dir)
      assert build.definitions == [definition]
      assert Map.keys(build.modules) |> Enum.sort() == Enum.sort([definition, role])
      assert {_file, bytecode} = build.modules[role]
      assert is_binary(bytecode)
      assert role.required_parameters() == []
      refute loaded?(script)
      refute loaded?(hidden)
    end

    test "a definition and a helper in another file load together", %{tmp_dir: dir} do
      helper = unique_module("Helper")
      write(dir, "helper.ex", plain(helper, "from helper"))
      user = unique_module("User")

      write(
        dir,
        "sub/user.ex",
        "defmodule #{inspect(user)}, do: def(f, do: #{inspect(helper)}.f())"
      )

      assert {:ok, _build} = load(dir)
      assert user.f() == "from helper"
    end

    test "a second load of a changed file replaces the module", %{tmp_dir: dir} do
      module = unique_module()
      write(dir, "m.ex", plain(module, 1))
      assert {:ok, _} = load(dir)
      assert module.f() == 1

      write(dir, "m.ex", plain(module, 2))
      assert {:ok, %{warnings: []}} = load(dir)
      assert module.f() == 2
    end

    test "a reload compiles a file against the new version of the modules it uses",
         %{tmp_dir: dir} do
      shared = unique_module("Shared")
      user = unique_module("User")

      # the shared file compiles slower than the one that uses it
      shared_source = fn value, more ->
        """
        defmodule #{inspect(shared)} do
          Process.sleep(200)
          defstruct [:v#{value}]
          defmacro m, do: #{value}
          #{more}
        end
        """
      end

      user_source = fn value, import, call ->
        """
        defmodule #{inspect(user)} do
          require #{inspect(shared)}, as: S
          import S, only: #{inspect(import)}
          def f, do: {S.m(), #{call}}
          def struct, do: %S{v#{value}: 1}
        end
        """
      end

      write(dir, "a_user.ex", user_source.(1, [m: 0], "m()"))
      write(dir, "shared.ex", shared_source.(1, ""))
      assert {:ok, _} = load(dir)
      assert user.f() == {1, 1}

      write(dir, "a_user.ex", user_source.(2, [added: 0], "added()"))
      write(dir, "shared.ex", shared_source.(2, "def added, do: :added"))
      assert {:ok, %{warnings: []}} = load(dir)
      assert user.f() == {2, :added}
      assert Map.has_key?(user.struct(), :v2)

      # only the macro changes: the file using it does not
      write(
        dir,
        "shared.ex",
        String.replace(shared_source.(2, "def added, do: :added"), "m, do: 2", "m, do: 3")
      )

      assert {:ok, %{warnings: []}} = load(dir)
      assert user.f() == {3, :added}
    end

    test "a reload expands macros anew, however the file names their module", %{tmp_dir: dir} do
      root = unique_module("Root")
      helpers = Module.concat(root, Helpers)

      # slower than the file that uses it, which it names too
      helpers_source = fn value ->
        """
        defmodule #{inspect(helpers)} do
          Process.sleep(200)
          @spec f(#{inspect(root)}.t()) :: #{inspect(root)}.t()
          @users [#{inspect(root)}]
          def users, do: @users
          def f(t), do: t
          defmacro m, do: #{value}
        end
        """
      end

      for directives <- [
            "require #{inspect(helpers)}, as: H",
            "alias __MODULE__, as: Root\nrequire Root.Helpers, as: H",
            "alias __MODULE__.{Helpers}\nrequire Helpers, as: H",
            "require Elixir.#{inspect(helpers)}, as: H"
          ] do
        write(dir, "a_root.ex", """
        defmodule #{inspect(root)} do
          @type t :: integer()
          #{directives}
          def value, do: H.m()
        end
        """)

        for value <- [1, 2] do
          write(dir, "helpers.ex", helpers_source.(value))
          assert {:ok, _} = load(dir)
          assert root.value() == value, directives
        end
      end
    end

    test "a reload runs the new version of a compile hook", %{tmp_dir: dir} do
      card = unique_module("ACard")
      shared = unique_module("Shared")

      write(dir, "a_card.ex", """
      defmodule #{inspect(card)} do
        @before_compile #{inspect(shared)}
      end
      """)

      for value <- [1, 2] do
        write(dir, "shared.ex", """
        defmodule #{inspect(shared)} do
          Process.sleep(200)
          @cards [#{inspect(card)}]
          def cards, do: @cards
          defmacro __before_compile__(_env), do: quote(do: def(value, do: #{value}))
        end
        """)

        assert {:ok, _} = load(dir)
        assert card.value() == value
      end
    end

    test "a missing directory is an error, an empty one a build of nothing", %{tmp_dir: dir} do
      assert {:error, [%{message: message}]} = load(Path.join(dir, "missing"))
      assert message =~ "does not exist"

      assert {:ok, %{modules: modules, definitions: []}} = load(dir)
      assert modules == %{}
    end

    test "syntax errors of all files are reported with file and line", %{tmp_dir: dir} do
      write(dir, "a.ex", "defmodule #{inspect(unique_module())} do\n  def f(, do: 1\nend\n")
      write(dir, "sub/b.ex", "defmodule #{inspect(unique_module())} do\n  def f do\n")
      ok = unique_module()
      write(dir, "ok.ex", plain(ok, 1))

      assert {:error, diagnostics} = load(dir)

      assert [%{file: "a.ex", position: {2, _}}, %{file: "sub/b.ex", position: {_, _}}] =
               Enum.sort_by(diagnostics, & &1.file)

      # nothing was compiled
      refute loaded?(ok)
      refute_received {:reported, _}
    end

    test "a file defining a module of the service is refused before compiling", %{tmp_dir: dir} do
      write(dir, "copy.ex", """
      defmodule SecantServiceWeb.Systems.Components do
        def copied, do: true
      end
      """)

      assert {:error, [%{file: "copy.ex", message: message}]} = load(dir)
      assert message =~ "SecantServiceWeb.Systems.Components"
      assert function_exported?(SecantServiceWeb.Systems.Components, :card_param, 1)
      refute function_exported?(SecantServiceWeb.Systems.Components, :copied, 0)
    end

    test "a file defining a preloaded module of the VM is refused", %{tmp_dir: dir} do
      write(dir, "erlang.ex", "defmodule :erlang do\nend\n")
      assert {:error, [%{message: message}]} = load(dir)
      assert message =~ ":erlang"
    end

    test "the same module in two files is refused", %{tmp_dir: dir} do
      module = unique_module()
      write(dir, "a.ex", plain(module, 1))
      write(dir, "b.ex", plain(module, 2))

      assert {:error, [%{message: message}]} = load(dir)
      assert message =~ "a.ex, b.ex"
      refute loaded?(module)
    end

    test "the same module twice in one file is refused", %{tmp_dir: dir} do
      module = unique_module()
      write(dir, "a.ex", plain(module, 1) <> plain(module, 2))

      assert {:error, [%{message: message}]} = load(dir)
      assert message =~ "more than once: a.ex, a.ex"
      refute loaded?(module)
    end

    test "a call to a missing function loads and warns with file and line", %{tmp_dir: dir} do
      module = unique_module()

      write(dir, "sub/m.ex", """
      defmodule #{inspect(module)} do
        def f, do: SecantServiceWeb.Systems.no_such_function()
      end
      """)

      # the compiler prints warnings as well as returning them
      assert {:ok, %{warnings: [warning]}} = load_failing(dir)
      assert %{severity: :warning, file: "sub/m.ex", position: {2, _}} = warning
      assert warning.message =~ "no_such_function"
    end

    test "report receives the names from the sources and each compiled module",
         %{tmp_dir: dir} do
      %{definition: definition, role: role} = definition(dir)

      assert {:ok, _} = load(dir)
      assert_received {:reported, parsed}
      assert Enum.sort(parsed) == Enum.sort([definition, role])
      assert_received {:reported, [first]}
      assert_received {:reported, [second]}
      assert Enum.sort([first, second]) == Enum.sort([definition, role])
    end

    test "the compiler options keep their previous values", %{tmp_dir: dir} do
      Code.put_compiler_option(:ignore_module_conflict, false)
      Code.put_compiler_option(:debug_info, false)
      write(dir, "m.ex", plain(unique_module(), 1))
      assert {:ok, _} = load(dir)
      assert Build.compiler_options() == [ignore_module_conflict: false, debug_info: false]

      write(dir, "bad.ex", "defmodule #{inspect(unique_module())}, do: def(f, do: nope)\n")
      assert {:error, _} = load_failing(dir)
      assert Build.compiler_options() == [ignore_module_conflict: false, debug_info: false]
    end
  end

  describe "rollback/2" do
    test "a failed load leaves neither of two changes in effect", %{tmp_dir: dir} do
      good = unique_module("Good")
      slow = unique_module("Slow")
      write(dir, "good.ex", plain(good, :old))
      write(dir, "slow.ex", plain(slow, :old))
      assert {:ok, active} = load(dir)

      write(dir, "good.ex", plain(good, :new))
      write(dir, "slow.ex", gate(slow, :new, true))
      flush_reported()
      test = self()

      task =
        Task.async(fn ->
          with_io(:stderr, fn -> Build.load(dir, &send(test, {:reported, &1})) end)
        end)

      assert_receive {:compiling, gate_pid, ^slow}, 5_000
      # the good file is compiled and in effect while the other one waits
      assert_receive {:reported, [^good]}, 5_000
      eventually(fn -> good.f() == :new end)

      send(gate_pid, :go)
      assert {{:error, diagnostics}, _stderr} = Task.await(task)
      assert messages(diagnostics) =~ "undefined_variable"

      Build.rollback(active, [good, slow])
      assert good.f() == :old
      assert slow.f() == :old
    end

    test "with no active build, rollback leaves none of the load's modules", %{tmp_dir: dir} do
      new = unique_module("New")
      bad = unique_module("Bad")
      write(dir, "new.ex", plain(new, 1))
      write(dir, "bad.ex", gate(bad, :bad, true))
      test = self()

      task =
        Task.async(fn ->
          with_io(:stderr, fn -> Build.load(dir, &send(test, {:reported, &1})) end)
        end)

      assert_receive {:reported, names}, 5_000
      assert_receive {:compiling, gate_pid, ^bad}, 5_000
      assert_receive {:reported, [^new]}, 5_000
      eventually(fn -> loaded?(new) end)

      send(gate_pid, :go)
      assert {{:error, _}, _stderr} = Task.await(task)

      Build.rollback(Build.empty(), names)
      refute loaded?(new)
      refute loaded?(bad)
    end

    test "a module of the service replaced under a computed name is restored", %{tmp_dir: dir} do
      service = SecantServiceWeb.Systems.DiscoveryProbe
      Code.ensure_loaded!(service)
      # later tests need the real module even if this one fails midway
      on_exit(fn -> Build.rollback(Build.empty(), [service]) end)

      write(dir, "computed.ex", """
      name = Module.concat(["SecantServiceWeb", "Systems", "DiscoveryProbe"])

      defmodule name do
        def replaced, do: true
      end
      """)

      assert {:error, [%{message: message}]} = load(dir)
      assert message =~ inspect(service)
      assert_received {:reported, []}
      assert_received {:reported, [^service]}

      Build.rollback(Build.empty(), [service])
      assert loaded?(service)
      assert service.system() == "DiscoveryProbe"
      refute function_exported?(service, :replaced, 0)
    end

    test "with the in-memory modules before the load, unreported modules are rolled back too" do
      service = SecantServiceWeb.Systems.DiscoveryProbe
      Code.ensure_loaded!(service)
      on_exit(fn -> Build.rollback(Build.empty(), [service]) end)
      before = Build.loaded_in_memory()
      refute service in before

      # loaded without being reported: a new module and a replaced one of the service
      stray = unique_module("Stray")
      Code.put_compiler_option(:ignore_module_conflict, true)

      with_io(:stderr, fn ->
        Code.compile_string(plain(stray, 1))
        Code.compile_string("defmodule #{inspect(service)}, do: def(replaced, do: true)")
      end)

      assert function_exported?(service, :replaced, 0)

      Build.rollback(Build.empty(), [], before)
      refute loaded?(stray)
      assert service.system() == "DiscoveryProbe"
      refute function_exported?(service, :replaced, 0)
    end

    test "rollback with the names reported before the compile was killed", %{tmp_dir: dir} do
      changed = unique_module("Changed")
      write(dir, "changed.ex", plain(changed, :old))
      assert {:ok, active} = load(dir)

      new = unique_module("New")
      slow = unique_module("Slow")
      write(dir, "changed.ex", plain(changed, :new))
      write(dir, "new.ex", plain(new, :new))
      write(dir, "slow.ex", gate(slow))
      flush_reported()
      test = self()

      {pid, ref} = spawn_monitor(fn -> Build.load(dir, &send(test, {:reported, &1})) end)
      assert_receive {:compiling, gate_pid, ^slow}, 5_000
      # the names from the sources, then the compiled ones
      assert_receive {:reported, parsed}, 5_000
      assert Enum.sort(parsed) == Enum.sort([changed, new, slow])
      reported = collect_reported([changed, new]) ++ parsed

      Process.exit(pid, :kill)
      Process.exit(gate_pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
      eventually(fn -> changed.f() == :new end)

      Build.rollback(active, reported)
      assert changed.f() == :old
      refute loaded?(new)
    end

    test "each contract breach fails the load and names the definition", %{tmp_dir: dir} do
      breaches = [
        {"does not exist", fn d, _r -> definition_source(d, unique_module("Nope")) end, nil},
        {"plot/0 is missing", nil,
         fn r ->
           "defmodule #{inspect(r)} do\n  def required_parameters, do: []\n  def card, do: nil\nend\n"
         end},
        {"boom", fn d, r -> raising_definition(d, r) end, nil},
        {"card/0 must return", nil,
         fn r ->
           String.replace(
             role_source(r),
             "def card, do: nil",
             "def card, do: %{body: &Function.identity/1}"
           )
         end},
        {"plot/0 must return", nil,
         fn r -> String.replace(role_source(r), "def plot, do: nil", "def plot, do: %{}") end},
        {"view(0) must return",
         fn d, r -> view_definition(d, r, "%{body: &Function.identity/1}") end, nil},
        {"view(0) must return",
         fn d, r ->
           view_definition(
             d,
             r,
             "%SecantServiceWeb.SystemView{required: %{\"current\" => [1, 2]}, body: &Function.identity/1}"
           )
         end, nil},
        {"view(0) must return",
         fn d, r ->
           view_definition(
             d,
             r,
             "%SecantServiceWeb.SystemView{expected: [\"current\"], body: &Function.identity/1}"
           )
         end, nil},
        {"view(0) must return",
         fn d, r ->
           view_definition(d, r, "%SecantServiceWeb.SystemView{required: %{}, body: nil}")
         end, nil},
        {"view(0) must return", pages_definition("[]"), nil},
        {"view(0) must return", pages_definition("[#{page()}], body: &Function.identity/1"), nil},
        {"view(0) must return", pages_definition("[#{page()}, #{page()}]"), nil},
        {"view(0) must return", pages_definition("[#{page(key: "Gas flow")}]"), nil},
        {"view(0) must return", pages_definition("[#{page(title: " ")}]"), nil},
        {"view(0) must return", pages_definition("[#{page(roles: "current")}]"), nil},
        {"view(0) must return", pages_definition("[#{page(roles: ["a..b"])}]"), nil},
        {"view(0) must return", pages_definition("[#{page(role: ["current"])}]"), nil},
        {"view(0) must return", pages_definition(~s([%{key: "a", title: "A"}])), nil},
        {"view(0) failed", fn d, r -> view_definition(d, r, "raise(\"boom\")") end, nil},
        {"thumbnail(0) must return", thumbnail_definition("%{}"), nil},
        {"thumbnail(0) must return", thumbnail_definition("fn _ -> raise(\"boom\") end"), nil},
        {"thumbnail(0) must return", thumbnail_definition("fn assigns -> assigns.sys end"), nil},
        {"thumbnail(0) failed", thumbnail_definition("raise(\"boom\")"), nil}
      ]

      for {expected, definition_fun, role_fun} <- breaches do
        File.rm_rf!(dir)
        File.mkdir_p!(dir)
        definition = unique_module("Def")
        role = Module.concat(definition, Role)
        definition_fun = definition_fun || fn d, r -> definition_source(d, r) end
        role_fun = role_fun || (&role_source/1)
        write(dir, "def.ex", definition_fun.(definition, role))
        write(dir, "def/role.ex", role_fun.(role))

        assert {:error, [%{message: message, file: "def.ex"}]} = load(dir),
               "expected a breach: #{expected}"

        assert message =~ inspect(definition)
        assert message =~ expected
        Build.rollback(Build.empty(), [definition, role])
        refute loaded?(definition)
      end

      # once corrected, the directory loads cleanly
      File.rm_rf!(dir)
      File.mkdir_p!(dir)
      definition = unique_module("Def")
      role = Module.concat(definition, Role)
      write(dir, "def.ex", definition_source(definition, role))
      write(dir, "def/role.ex", role_source(role))
      assert {:ok, %{definitions: [^definition]}} = load(dir)
    end
  end

  defp pages_definition(pages),
    do: fn d, r -> view_definition(d, r, "%SecantServiceWeb.SystemView{pages: #{pages}}") end

  defp page(attrs \\ []) do
    fields = Keyword.merge([key: "a", title: "A", roles: ["current"]], attrs)

    "%{" <>
      Enum.map_join(fields, ", ", fn {k, v} -> "#{k}: #{inspect(v)}" end) <>
      ", body: &Function.identity/1}"
  end

  defp thumbnail_definition(thumbnail) do
    fn definition, role ->
      String.replace(
        definition_source(definition, role),
        "def roles(_version)",
        "def thumbnail(_version), do: #{thumbnail}\n  def roles(_version)"
      )
    end
  end

  defp view_definition(definition, role, view) do
    String.replace(
      definition_source(definition, role),
      "def roles(_version)",
      "def view(_version), do: #{view}\n  def roles(_version)"
    )
  end

  test "a definition with a drawing loads, and gives it", %{tmp_dir: dir} do
    definition = unique_module("Def")
    role = Module.concat(definition, Role)
    draw = ~S|fn _assigns -> {:safe, "<circle r='3' />"} end|
    write(dir, "def.ex", thumbnail_definition(draw).(definition, role))
    write(dir, "def/role.ex", role_source(role))

    assert {:ok, %{definitions: [^definition]}} = load(dir)
  end

  describe "views" do
    test "a definition with a valid view loads, and one without views as before",
         %{tmp_dir: dir} do
      %{definition: with_view} = definition(dir, view: "hi")
      %{definition: without} = definition(dir)

      assert {:ok, %{definitions: definitions}} = load(dir)
      assert Enum.sort(definitions) == Enum.sort([with_view, without])
    end

    test "a view with pages loads", %{tmp_dir: dir} do
      definition = unique_module("Paged")
      role = Module.concat(definition, Role)
      pages = "[#{page()}, #{page(key: "gas-flow_2", roles: ["gas.mfc_1"])}]"
      write(dir, "def.ex", pages_definition(pages).(definition, role))
      write(dir, "def/role.ex", role_source(role))
      assert {:ok, %{definitions: [^definition]}} = load(dir)
    end

    test "a view matches from the directory with and without `expected`", %{tmp_dir: dir} do
      %{definition: plain} = definition(dir, view: "hi", system: "Plain")
      %{definition: expecting} = definition(dir, view: "hi", system: "Expecting")
      file = Enum.find(Path.wildcard(dir <> "/*.ex"), &(File.read!(&1) =~ inspect(expecting)))
      source = File.read!(file)

      with_expected =
        String.replace(source, "SystemView{", ~s(SystemView{expected: %{"t" => []}, ))

      assert with_expected != source
      File.write!(file, with_expected)
      assert {:ok, _} = load(dir)

      node = %{
        custom_properties: %{
          "systems" => %{
            "a" => %{"system" => "Plain:0", "modules" => %{"current" => "m"}},
            "b" => %{"system" => "Expecting:0", "modules" => %{"current" => "m"}}
          }
        },
        modules: [%{name: "m", parameters: [%{name: "value"}], commands: []}]
      }

      previous = Application.fetch_env(:secant_service, :systems)
      Application.put_env(:secant_service, :systems, [plain, expecting])

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:secant_service, :systems, value)
          :error -> Application.delete_env(:secant_service, :systems)
        end
      end)

      assert %{"a" => %{absent: none}, "b" => %{absent: absent}} =
               SecantServiceWeb.Systems.views(node)

      assert none == %{}
      assert absent == %{"t" => :expected}
    end
  end

  defp raising_definition(definition, role) do
    String.replace(
      definition_source(definition, role),
      "def roles(_version), do: %{\"current\" => #{inspect(role)}}",
      "def roles(_version), do: raise(\"boom\")"
    )
  end

  # the compiled modules reported so far, until all of `expected` were
  defp collect_reported(expected, acc \\ []) do
    if Enum.all?(expected, &(&1 in acc)) do
      acc
    else
      assert_receive {:reported, names}, 5_000
      collect_reported(expected, names ++ acc)
    end
  end
end
