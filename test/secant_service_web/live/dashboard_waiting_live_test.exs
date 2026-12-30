defmodule SecantServiceWeb.DashboardWaitingLiveTest do
  @moduledoc """
  The dashboard of a copy of the service that does not record: it says why,
  and connects to nothing.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  alias SecantClient.NodeSupervisor

  @modules %{"temp" => ["value", "status"]}

  defp open(conn) do
    {:ok, view, _html} = live(conn, "/dashboard")
    render_async(view)
    view
  end

  # also as an event sent by hand, without the button
  defp assert_refused(view) do
    assert has_element?(view, "#scan-btn[disabled]") or not has_element?(view, "#scan-btn")
    assert has_element?(view, "#connect-btn[disabled]") or not has_element?(view, "#connect-btn")
    refute has_element?(view, "#connect-node-empty-form")

    render_hook(view, "connect-node", %{"host" => "127.0.0.1", "port" => "1"})
    assert has_element?(view, "#flash-error")

    for event <- ["trigger-node-scan", "open_connect_modal"] do
      render_hook(view, "lv:clear-flash", %{"key" => "error"})
      refute has_element?(view, "#flash-error")
      render_hook(view, event, %{})
      assert has_element?(view, "#flash-error")
    end

    refute has_element?(view, "#connect-node-modal")
    assert NodeSupervisor.remembered() == []
  end

  for {reason, text} <- [
        other_copy: "Another copy of the service is recording",
        database: "the database can't be reached",
        soon: "about to start"
      ] do
    test "says #{reason} and refuses to connect and to scan", %{conn: conn} do
      set_recording_status({:waiting, unquote(reason)})
      view = open(conn)
      assert has_element?(view, "#not-recording", unquote(text))
      assert_refused(view)
    end
  end

  test "connects to nothing before the known nodes are there", %{conn: conn} do
    view = open(conn)
    :ok = Supervisor.terminate_child(SecantService.Recording, SecantService.NodeSupervisor)

    on_exit(fn ->
      Supervisor.restart_child(SecantService.Recording, SecantService.NodeSupervisor)
    end)

    render_hook(view, "connect-node", %{"host" => "127.0.0.1", "port" => "1"})
    assert has_element?(view, "#flash-error", "about to start")
    assert NodeSupervisor.remembered() == []
  end

  test "an open page follows when recording starts and stops", %{conn: conn} do
    set_recording_status({:waiting, :other_copy})
    view = open(conn)

    set_recording_status(:recording)
    refute has_element?(view, "#not-recording")
    assert has_element?(view, "#connect-node-empty-form")

    node_id = unique_node_id()
    state = connect_node(node_id, raw_description("lab", @modules))
    eventually(fn -> has_element?(view, "[id='uuid-#{state.uuid}']") end)
    render_async(view)

    # another copy has taken over: as RecordingControl says it
    set_recording_status({:waiting, :other_copy})
    assert has_element?(view, "#not-recording")
    assert_refused(view)

    for message <- [{:node_services_stopped, node_id}, {:node_closed, node_id}],
        do:
          Phoenix.PubSub.broadcast(
            SecantService.PubSub,
            SecantService.Topics.node_services(),
            message
          )

    eventually(fn -> not has_element?(view, "[id='uuid-#{state.uuid}']") end)
    assert has_element?(view, "#not-recording")
    assert has_element?(view, "#flash-info", "Recording has stopped")
  end
end
