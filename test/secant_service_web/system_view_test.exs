defmodule SecantServiceWeb.SystemViewTest do
  @moduledoc """
  What a view's own component uses: `run_command/4`, and the size of a
  value update through a body that renders a component.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component

  alias Phoenix.LiveView.Diff
  alias SecantServiceWeb.SystemsLive.Show
  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.TestSystems.SampleQueue

  describe "apply_batch/3 and apply_poll_intervals/3" do
    @index %{{"cur", "value"} => ["current"], {"cur", "target"} => ["current", "X.current"]}
    @poll_index %{"cur" => ["current", "X.current"]}

    defp reading(value, t \\ 1.0), do: %{data_report: [value, %{t: t}], datainfo: %{}}

    test "ignores unread parameters and identical readings, propagates timestamp-only refreshes, and fans out to every role" do
      values = %{{"current", "value"} => reading(1.0, 1.0)}
      assert Show.apply_batch(values, @index, %{{"cur", "status"} => reading(2.0)}) == :unchanged
      assert Show.apply_batch(values, @index, %{{"other", "value"} => reading(2.0)}) == :unchanged

      assert Show.apply_batch(values, @index, %{{"cur", "value"} => reading(1.0, 1.0)}) ==
               :unchanged

      assert {:changed, refreshed} =
               Show.apply_batch(values, @index, %{{"cur", "value"} => reading(1.0, 2.0)})

      assert refreshed[{"current", "value"}] == reading(1.0, 2.0)

      assert {:changed, updated} =
               Show.apply_batch(%{}, @index, %{{"cur", "target"} => reading(3.0)})

      assert updated[{"current", "target"}] == reading(3.0)
      assert updated[{"X.current", "target"}] == reading(3.0)
    end

    test "tracks role module pollinterval changes without requiring pollinterval in reads" do
      assert Show.apply_poll_intervals(%{}, @poll_index, %{{"cur", "status"} => reading(1.0)}) ==
               :unchanged

      assert Show.apply_poll_intervals(%{}, @poll_index, %{
               {"other", "pollinterval"} => reading(2.0)
             }) == :unchanged

      assert {:changed, polls} =
               Show.apply_poll_intervals(%{}, @poll_index, %{
                 {"cur", "pollinterval"} => reading(2.5)
               })

      assert polls == %{"current" => 2_500, "X.current" => 2_500}

      assert Show.apply_poll_intervals(polls, @poll_index, %{
               {"cur", "pollinterval"} => reading(2.5)
             }) == :unchanged

      assert {:changed, cleared} =
               Show.apply_poll_intervals(polls, @poll_index, %{
                 {"cur", "pollinterval"} => reading(0.0)
               })

      assert cleared == %{}
    end
  end

  describe "the levels of declarations" do
    @part %{
      required: %{"flow" => ["value"]},
      expected: %{"flow" => ["status"], "valve" => ["value"]},
      optional: %{"valve" => ["target"], "lamp" => ["value"]},
      commands: %{"flow" => ["stop"]}
    }

    test "expected/1 and optional/1 weaken them, and never strengthen" do
      expected = SystemView.expected(@part)
      assert expected.required == %{}
      assert %{"flow" => flow, "valve" => ["value"]} = expected.expected
      assert Enum.sort(flow) == ["status", "value"]
      assert expected.optional == @part.optional
      assert expected.commands == @part.commands

      optional = SystemView.optional(@part)
      assert {optional.required, optional.expected} == {%{}, %{}}
      assert Map.keys(optional.optional) == ["flow", "lamp", "valve"]
      assert Enum.sort(optional.optional["valve"]) == ["target", "value"]

      # declarations written before `expected` existed
      old = %{required: %{"flow" => ["value"]}, optional: %{}, commands: %{}}
      assert SystemView.optional(old).optional == %{"flow" => ["value"]}
      assert SystemView.expected(old).expected == %{"flow" => ["value"]}
    end

    test "at/2 and merge/1 carry them, and the strictest of a role counts" do
      merged = SystemView.merge([SystemView.at(@part, "a"), SystemView.optional(@part)])
      assert merged.expected == %{"a.flow" => ["status"], "a.valve" => ["value"]}

      assert SystemView.level(merged, "a.flow") == :required
      assert SystemView.level(merged, "a.valve") == :expected
      assert SystemView.level(merged, "a.lamp") == :optional
      assert SystemView.level(merged, "flow") == :optional

      twice = SystemView.merge([SystemView.expected(@part), SystemView.optional(@part)])
      assert SystemView.level(twice, "flow") == :expected
      assert SystemView.level(SystemView.merge([twice, @part]), "flow") == :required
    end

    test "a view works with them as a map does" do
      view = %SystemView{required: %{"flow" => ["value"]}, body: &Function.identity/1}
      assert %SystemView{expected: %{"flow" => ["value"]}} = SystemView.expected(view)
      assert %SystemView{required: %{"x.flow" => ["value"]}} = SystemView.at(view, "x")
    end
  end

  describe "run_command/4" do
    test "in a live view the caller is sent the command" do
      sys = %Context{mode: :live, node: %{uuid: "s1"}, nodes: %{"X.current" => %{uuid: "s2"}}}

      assert SystemView.run_command(sys, "queue", "_move", ~s({"position": 0})) == :ok
      assert_received {:sv_command, "queue", "_move", ~s({"position": 0}), "s1"}

      assert SystemView.run_command(sys, "X.current", "stop") == :ok
      assert_received {:sv_command, "X.current", "stop", nil, "s2"}
    end

    test "in a historical view nothing is sent" do
      sys = %Context{mode: :historical}

      assert SystemView.run_command(sys, "queue", "_move", "1") == :ok
      assert SystemView.run_command(sys, "queue", "stop") == :ok
      refute_received {:sv_command, _, _, _, _}
    end
  end

  describe "a body with a component" do
    # as a page renders a body (`SystemView.body_assigns/1`)
    defp page(assigns) do
      ~H"""
      <section>{@body.(SystemView.body_assigns(assigns))}</section>
      """
    end

    defp sys(value) do
      info = %{"type" => "double"}

      %Context{
        system: %{local_name: "queue1", system: "SampleQueue", version: 0, description: nil},
        modules: %{
          "queue" => %{
            name: "queue_mod",
            parameters: [%{name: "value", datainfo: info, readonly: true}],
            commands: [%{name: "_move", argument: %{"type" => "int"}, datainfo: %{}}]
          }
        },
        reads: %{"queue" => ["value"]},
        commands: %{"queue" => ["_move"]},
        values: %{{"queue", "value"} => %{data_report: [value, %{t: 1.0}], datainfo: info}},
        mode: :live,
        writable?: true,
        node: %{host: "localhost", port: 10_800, uuid: "u1"},
        location: Context.location("u1", "queue1")
      }
    end

    test "a value update re-sends nothing of the component" do
      socket = %Phoenix.LiveView.Socket{}
      body = &SampleQueue.View.body/1
      old = sys(1.0)
      new = sys(7.5)

      {first, prints, components} =
        Diff.render(
          socket,
          page(%{__changed__: nil, body: body, sys: old}),
          Diff.new_fingerprints(),
          Diff.new_components()
        )

      # the component came with the first render
      assert [{_cid, rendered}] = Map.to_list(first.c)
      assert Jason.encode!(rendered) =~ "Move"

      {update, _prints, _components} =
        Diff.render(
          socket,
          page(%{__changed__: %{sys: old, body: true}, body: body, sys: new}),
          prints,
          components
        )

      assert Jason.encode!(update) =~ "7.5"
      refute Map.has_key?(update, :c)
    end
  end
end
