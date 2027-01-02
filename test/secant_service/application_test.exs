defmodule SecantService.ApplicationTest do
  use ExUnit.Case, async: false

  # A web server without a port or certificate then stops the app before it connects to a
  # node, and the pages find all they need from the first request.
  test "the web server starts before the recording, and after what its pages read" do
    # Supervisor.which_children/1 returns children in reverse start order
    started =
      SecantService.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(&elem(&1, 0))
      |> Enum.reverse()

    position = fn id -> Enum.find_index(started, &(&1 == id)) end

    assert List.last(started) == SecantService.RecordingControl
    assert position.(SecantServiceWeb.Endpoint) < position.(SecantService.RecordingControl)

    for id <- [
          SecantService.Repo,
          SecantService.NodeRuntime,
          SecantServiceWeb.SystemNav.Cache,
          SecantServiceWeb.DistributedSystems
        ],
        do: assert(position.(id) < position.(SecantServiceWeb.Endpoint))

    # recording ends with the NodeRuntime, and hands cycles over to jobs until then
    assert position.(Oban) < position.(SecantService.NodeRuntime)

    # which starts nothing that records or connects by itself
    runtime = Supervisor.which_children(SecantService.NodeRuntime)
    refute List.keymember?(runtime, SecantService.RecordingControl, 0)
  end
end
