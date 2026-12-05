defmodule SecantService.ReleaseTest do
  @moduledoc "Checking a definitions directory the way `bin/check_systems` does."
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import SecantServiceWeb.RuntimeSystems, only: [setup_cleanup: 0, definition: 2, write: 3]

  alias SecantService.Release
  alias SecantServiceWeb.Systems.Build

  @moduletag :tmp_dir

  setup do
    setup_cleanup()
  end

  test "a valid directory lists its definitions", %{tmp_dir: dir} do
    %{definition: definition} = definition(dir, system: "PowerSupply")

    assert {:ok, text} = Release.systems_check(dir)
    assert text =~ "1 system definition(s)"
    assert text =~ "#{inspect(definition)}: PowerSupply [0]"
  end

  test "the sample directory the image build checks loads" do
    on_exit(fn ->
      for module <- [
            SampleSystems.PowerSupply,
            SampleSystems.PowerSupply.Current,
            SampleSystems.PowerSupply.View,
            SampleSystems.GasManifold
          ],
          do: Build.remove(module)
    end)

    assert {:ok, text} = Release.systems_check("test/fixtures/systems_sample")
    assert text =~ "SampleSystems.PowerSupply: PowerSupply [0]"
    assert text =~ "SampleSystems.GasManifold: GasManifold [0]"
    refute text =~ "warning"
  end

  test "a broken directory gives its errors with file and line", %{tmp_dir: dir} do
    write(dir, "sub/bad.ex", "defmodule RuntimeSystemsTest.Bad do\n  def f, do: nope\nend\n")

    {result, _stderr} = with_io(:stderr, fn -> Release.systems_check(dir) end)
    assert {:error, text} = result
    assert text =~ "does not load"
    assert text =~ "sub/bad.ex:2:"
    assert text =~ ~s(undefined variable "nope")
  end
end
