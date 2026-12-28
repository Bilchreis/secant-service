defmodule SecantServiceWeb.Systems.CompileOrderTest do
  @moduledoc "Which files of a definitions directory are compiled before which."
  use ExUnit.Case, async: true

  alias SecantServiceWeb.Systems.CompileOrder

  # `[{file, modules, source}]`; the modules' names are given, as `Build`
  # reads them
  defp groups(files) do
    CompileOrder.groups(
      for {file, modules, source} <- files, do: {file, Code.string_to_quoted!(source), modules}
    )
  end

  # the groups of `a.ex`, holding `source`, and `z.ex`, defining `Org.Kit.Z`
  defp with_z(source) do
    groups([
      {"a.ex", [Org.A], "defmodule Org.A do\n#{source}\nend"},
      {"z.ex", [Org.Kit.Z], "defmodule Org.Kit.Z do\nend"}
    ])
  end

  test "files without references are compiled together" do
    assert with_z("def f, do: Other.Z.f()") == [["a.ex", "z.ex"]]
    assert groups([]) == []
  end

  test "a file comes after the one it refers to, however it names it" do
    for source <- [
          "import Org.Kit.Z",
          "def f, do: Org.Kit.Z.f()",
          "alias Org.Kit.Z\ndef f, do: Z.f()",
          "alias Org.Kit\ndef f, do: Kit.Z.f()",
          "alias Org.Kit, as: K\ndef f, do: K.Z.f()",
          "alias Org.Kit, warn: false, as: K\ndef f, do: K.Z.f()",
          "alias Org.{Kit, Other}\nalias Kit.Z, as: Y\ndef f, do: Y.f()",
          "import Org.Kit.{Z}",
          "alias __MODULE__.X\ndef f, do: :\"Elixir.Org.Kit.Z\".f()",
          "def f(assigns), do: ~H\"<Org.Kit.Z.card />\"",
          "alias Org.Kit\ndef f(assigns), do: ~H\"<Kit.Z.card />\""
        ] do
      assert with_z(source) == [["z.ex"], ["a.ex"]], source
    end
  end

  test "a module named relative to the file's own" do
    assert groups([
             {"a.ex", [Org.A], "defmodule Org.A do\ndef f, do: __MODULE__.Role.f()\nend"},
             {"a/role.ex", [Org.A.Role], "defmodule Org.A.Role do\nend"}
           ]) == [["a/role.ex"], ["a.ex"]]
  end

  test "a module of a group named relative to the file's own, or by its full name" do
    for source <- [
          "alias __MODULE__.{Z, Other}\nrequire Z",
          "alias __MODULE__, as: Root\nrequire Root.Z",
          "alias __MODULE__, as: Root\nalias Root.Z, as: Y\nimport Y",
          "alias __MODULE__.{Z, Other}\ndef f, do: Z.f()",
          "require Elixir.Org.A.Z, as: Z",
          "alias Other.Org\nimport Elixir.Org.A.Z"
        ] do
      assert groups([
               {"a.ex", [Org.A], "defmodule Org.A do\n#{source}\nend"},
               {"z.ex", [Org.A.Z], "defmodule Org.A.Z do\nend"}
             ]) == [["z.ex"], ["a.ex"]],
             source
    end
  end

  test "an alias that expands to itself ends" do
    assert with_z("alias Z.Z\ndef f, do: Z.f()") == [["a.ex", "z.ex"]]
  end

  test "each level is one group" do
    assert groups([
             {"a.ex", [A], "defmodule A do\nuse B\nend"},
             {"b.ex", [B], "defmodule B do\nimport C\nend"},
             {"c.ex", [C], "defmodule C do\nend"},
             {"d.ex", [D], "defmodule D do\nimport C\nend"}
           ]) == [["c.ex"], ["b.ex", "d.ex"], ["a.ex"]]
  end

  test "in a circle, what matters while compiling comes first" do
    list = "defmodule List1 do\nalias Card1\ndef all, do: [Card1]\nend"

    for use <- ["import List1", "def f do\nimport List1\nend", "def f, do: %List1{}"] do
      assert groups([
               {"card.ex", [Card1], "defmodule Card1 do\n#{use}\nend"},
               {"list.ex", [List1], list}
             ]) == [["list.ex"], ["card.ex"]]
    end
  end

  test "in a circle, types do not count as needed while compiling" do
    for type <- [
          "@spec m(A.t()) :: A.t()",
          "@type t :: A.t()",
          "@typep p :: A.t()",
          "@opaque o :: A.t()",
          "@callback c(A.t()) :: :ok",
          "@macrocallback c(A.t()) :: Macro.t()"
        ] do
      assert groups([
               {"a.ex", [A], "defmodule A do\nrequire Z\nend"},
               {"z.ex", [Z], "defmodule Z do\n#{type}\nend"}
             ]) == [["z.ex"], ["a.ex"]],
             type
    end
  end

  test "in a circle, a struct in a type counts, and a name in an attribute gives way" do
    for source <- ["@spec m(%Z{}) :: :ok", "@type t :: %Z{}"] do
      assert groups([
               {"a.ex", [A], "defmodule A do\n#{source}\nend"},
               {"z.ex", [Z], "defmodule Z do\ndef a, do: A.b()\nend"}
             ]) == [["z.ex"], ["a.ex"]],
             source
    end

    for source <- [
          "require Z\ndef a, do: Z.m()",
          "@before_compile Z",
          "@before_compile {Z, :m}",
          "@after_compile Z",
          "@on_definition Z",
          "@derive {Z, only: [:a]}\ndefstruct [:a]"
        ] do
      assert groups([
               {"a.ex", [A], "defmodule A do\n#{source}\nend"},
               {"z.ex", [Z], "defmodule Z do\n@cards [A]\ndef cards, do: @cards\nend"}
             ]) == [["z.ex"], ["a.ex"]],
             source
    end
  end

  test "a circle of references for running only is compiled together" do
    assert groups([
             {"a.ex", [A], "defmodule A do\ndef f, do: B.f()\nend"},
             {"b.ex", [B], "defmodule B do\ndef f, do: A.f()\nend"},
             {"c.ex", [C], "defmodule C do\nimport A\nend"}
           ]) == [["a.ex", "b.ex"], ["c.ex"]]
  end
end
