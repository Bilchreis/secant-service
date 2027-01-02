defmodule SecantServiceWeb.NodeOperationsLiveTest do
  @moduledoc "The changes and commands a dashboard sends, and which of them wait for another."
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures, only: [put_accessible: 4]

  alias SecantService.FakeNodeStatem
  alias SecantServiceWeb.DashboardLive
  alias SecantServiceWeb.NodeOperations

  @modules %{"temp" => ~w(value status target), "press" => ~w(value status)}

  setup %{conn: conn} do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())
    on_exit(fn -> Application.delete_env(:secant_service, :node_operation_starter) end)
    node_id = unique_node_id()

    raw =
      for name <- [:go, :stop],
          reduce: raw_description("eq-ops", @modules) do
        raw ->
          put_accessible(raw, "temp", name, %{datainfo: %{type: "command"}, description: "run"})
      end

    connect_node(node_id, raw, notify: self())
    assert_receive {:node_services_ready, ^node_id, _}, 5_000

    {:ok, view, _html} = live(conn, "/dashboard?node=#{topic(node_id)}&module=temp")
    render_async(view)
    {:ok, view: view, node_id: node_id}
  end

  defp widget(kind, node_id, name), do: "#{kind}:#{topic(node_id)}:temp:#{name}"

  defp set(view, widget, value),
    do: view |> element(~s([id="set-form:#{widget}"])) |> render_submit(%{"value" => value})

  defp run(view, widget),
    do: view |> element(~s([id="cmd-form:#{widget}"])) |> render_submit()

  defp feedback?(view, widget, text),
    do: has_element?(view, ~s([id="set-feedback:#{widget}"]), text)

  defp changes(node_id),
    do: for({:change, _, _, _} = change <- FakeNodeStatem.requests(node_id), do: change)

  test "a change is not sent again while it is outstanding, by no widget", ctx do
    %{view: view, node_id: node_id} = ctx
    inspector = widget("parameter_value", node_id, "target")
    card = widget("module_dash", node_id, "target")

    FakeNodeStatem.hold(node_id, :change)
    set(view, inspector, "5")
    assert_receive {:fake_request, _, {:change, "temp", "target", "5"}}, 2_000
    assert feedback?(view, inspector, "Sending to node")

    set(view, card, "6")
    assert feedback?(view, card, "still being sent")
    assert feedback?(view, inspector, "Sending to node")

    FakeNodeStatem.release(node_id, :change)
    eventually(fn -> feedback?(view, inspector, "Accepted: 5") end)
    refute feedback?(view, card, "Accepted")
    assert [_] = changes(node_id)

    set(view, card, "6")
    eventually(fn -> feedback?(view, card, "Accepted: 6") end)
  end

  test "a widget that was mounted anew does not send the change again", ctx do
    %{view: view, node_id: node_id} = ctx
    inspector = widget("parameter_value", node_id, "target")
    FakeNodeStatem.hold(node_id, :change)
    set(view, inspector, "5")
    assert_receive {:fake_request, _, {:change, "temp", "target", "5"}}, 2_000

    for module <- ["press", "temp"] do
      render_click(view, "select_module", %{"module" => module})
      render_async(view)
    end

    refute feedback?(view, inspector, "Sending to node")
    set(view, inspector, "6")
    eventually(fn -> feedback?(view, inspector, "still being sent") end)

    FakeNodeStatem.release(node_id, :change)
    eventually(fn -> feedback?(view, inspector, "Accepted: 5") end)
    assert [_] = changes(node_id)
  end

  test "a command runs once at a time, and stop always", %{view: view, node_id: node_id} do
    FakeNodeStatem.hold(node_id, :do)
    run(view, widget("inspector", node_id, "go"))
    assert_receive {:fake_request, _, {:do, "temp", "go", _}}, 2_000

    button = ~s([id="cmd-form:#{widget("inspector", node_id, "go")}"] button)
    assert has_element?(view, button <> "[disabled]")

    run(view, widget("inspector_bar", node_id, "go"))
    eventually(fn -> render(view) =~ "temp:go: still running" end)

    for _ <- 1..2 do
      run(view, widget("inspector", node_id, "stop"))
      assert_receive {:fake_request, _, {:do, "temp", "stop", _}}, 2_000
    end

    refute_received {:fake_request, _, {:do, "temp", "go", _}}
    FakeNodeStatem.release(node_id, :do)
    eventually(fn -> has_element?(view, button <> ":not([disabled])") end)
  end

  @tag :capture_log
  test "a change that crashed is reported, and can be sent again", ctx do
    %{view: view, node_id: node_id} = ctx
    inspector = widget("parameter_value", node_id, "target")

    Application.put_env(:secant_service, :node_operation_starter, fn _job ->
      Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn -> raise "broken" end)
    end)

    set(view, inspector, "5")
    eventually(fn -> feedback?(view, inspector, "may or may not have been applied") end)

    Application.delete_env(:secant_service, :node_operation_starter)
    set(view, inspector, "5")
    eventually(fn -> feedback?(view, inspector, "Accepted: 5") end)
  end

  test "a change is carried out when the page is closed", %{view: view, node_id: node_id} do
    test = self()

    Application.put_env(:secant_service, :node_operation_starter, fn job ->
      task =
        Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
          receive do: (:run -> job.())
        end)

      send(test, {:job, task.pid})
      task
    end)

    set(view, widget("parameter_value", node_id, "target"), "5")
    assert_receive {:job, job}
    Process.flag(:trap_exit, true)
    GenServer.stop(view.pid, {:shutdown, :closed})
    send(job, :run)
    assert_receive {:fake_request, _, {:change, "temp", "target", "5"}}, 2_000
  end

  test "a click the page has taken is carried out when it closes at once" do
    test = self()

    for {name, job} <- [go: :first, go: :second, stop: :stop] do
      key = {:cmd, "host", "1", "temp", "#{name}"}
      run = fn -> send(test, {:ran, job}) end
      NodeOperations.request(key, run, &send(test, {:reply, job, &1}))
    end

    socket = %Phoenix.LiveView.Socket{private: %{node_operations: %{}}}
    DashboardLive.Index.terminate({:shutdown, :closed}, socket)
    assert_receive {:ran, :first}
    assert_receive {:ran, :stop}
    assert_received {:reply, :second, {:error, :busy}}
    refute_received {:ran, :second}
  end
end
