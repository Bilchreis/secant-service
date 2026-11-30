defmodule SecantServiceWeb.Systems.LoaderSupervisionTest do
  @moduledoc """
  The loader runs only with a directory set, under a supervisor of its own
  that gives up on a crash-looping loader without taking its parent down.
  """
  use ExUnit.Case, async: false

  import SecantServiceWeb.RuntimeSystems, only: [setup_cleanup: 0]

  alias SecantServiceWeb.Systems.Loader

  @moduletag :tmp_dir
  @moduletag :capture_log

  @supervisor SecantServiceWeb.Systems.LoaderSupervisor

  setup do
    setup_cleanup()
  end

  test "without a directory set the application starts no loader" do
    assert Application.get_env(:secant_service, :systems_dir) == nil
    ids = for {id, _, _, _} <- Supervisor.which_children(SecantService.Supervisor), do: id
    refute @supervisor in ids
    assert Process.whereis(Loader) == nil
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

    loader_supervisor = Process.whereis(@supervisor)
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
end
