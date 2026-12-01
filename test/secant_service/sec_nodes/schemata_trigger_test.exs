defmodule SecantService.SecNodes.SchemataTriggerTest do
  @moduledoc """
  Where a node's systems are defined is resolved in the background after it
  is stored, and kept with it: the recorded node shows those links without
  fetching its repositories again.
  """
  use SecantService.DataCase, async: false
  use Oban.Testing, repo: SecantService.Repo

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SecantService.{Schemata, SecNodes}
  alias SecantService.SecNodes.SecNode
  alias SecantService.SecNodes.SecNode.AshOban.Worker.ResolveSchemata

  @endpoint SecantServiceWeb.Endpoint

  @repo "kind: Repository\nname: Magnets\nfiles: [ps.yaml]\nsystems: [PowerSupply:0, Other:1]\n"
  @ps "---\nkind: System\nname: PowerSupply\nversion: 0\n"

  setup do
    # the cache server's tasks see the stub only when it is shared
    Req.Test.set_req_test_to_shared()
    on_exit(fn -> Req.Test.set_req_test_to_private() end)
    :ok
  end

  defp serve(files) do
    Req.Test.stub(Schemata, fn conn ->
      case Map.fetch(files, Path.basename(conn.request_path)) do
        {:ok, body} -> Plug.Conn.send_resp(conn, 200, body)
        :error -> Plug.Conn.send_resp(conn, 404, "not found")
      end
    end)
  end

  # a URL of its own: the cache outlives the test
  defp repo_url,
    do: "https://git.example.org/magnets/-/raw/main/magnets.yaml?t=#{System.unique_integer()}"

  defp store_node(url) do
    generate(
      sec_node(
        custom_properties: %{
          "schemata" => [url],
          "systems" => %{"mag" => %{"system" => "PowerSupply:0", "modules" => %{}}}
        }
      )
    )
  end

  defp args(node), do: %{"primary_key" => %{"uuid" => node.uuid}}

  defp stored(node), do: SecNodes.get_sec_node!(node.uuid).schemata

  test "a stored node is queued, and its job stores the schema links" do
    serve(%{"magnets.yaml" => @repo, "ps.yaml" => @ps})
    node = store_node(repo_url())

    assert node.schemata == nil
    assert_enqueued(worker: ResolveSchemata, args: args(node))

    AshOban.Test.schedule_and_run_triggers({SecNode, :resolve_schemata})

    index = node |> stored() |> Schemata.load()
    assert [%{name: "Magnets", ok?: true}] = index.repositories

    assert %{url: "https://git.example.org/magnets/-/blob/main/ps.yaml#L3"} =
             Schemata.definition(index, "PowerSupply", 0)

    # only the systems the node uses
    assert Map.keys(index.systems) == ["PowerSupply:0"]
  end

  test "a file that is not there is final: what loaded is stored at once" do
    serve(%{"magnets.yaml" => @repo})
    node = store_node(repo_url())

    perform_job(ResolveSchemata, args(node), attempt: 1, max_attempts: 5)

    index = node |> stored() |> Schemata.load()
    assert [%{name: "Magnets", ok?: true, complete?: false}] = index.repositories
    assert Schemata.definition(index, "PowerSupply", 0)
  end

  test "a failure that may pass is retried, and what loaded is stored after the last attempt" do
    Req.Test.stub(Schemata, fn conn ->
      case Path.basename(conn.request_path) do
        "magnets.yaml" -> Plug.Conn.send_resp(conn, 200, @repo)
        "ps.yaml" -> Plug.Conn.send_resp(conn, 503, "busy")
      end
    end)

    node = store_node(repo_url())

    assert_raise Ash.Error.Invalid, ~r/schemata will be resolved again/, fn ->
      perform_job(ResolveSchemata, args(node), attempt: 1, max_attempts: 5)
    end

    assert stored(node) == nil

    perform_job(ResolveSchemata, args(node), attempt: 5, max_attempts: 5)

    # the repository loaded, its file did not: the system links to the repository
    index = node |> stored() |> Schemata.load()
    assert [%{name: "Magnets", ok?: true, complete?: false}] = index.repositories
    assert Schemata.definition(index, "PowerSupply", 0)
  end

  test "a node without schemata stores an empty index" do
    node = generate(sec_node())
    perform_job(ResolveSchemata, args(node))
    assert node |> stored() |> Schemata.load() == Schemata.empty()
  end

  test "the recorded node shows the stored links without fetching again" do
    serve(%{"magnets.yaml" => @repo, "ps.yaml" => @ps})
    node = store_node(repo_url())
    perform_job(ResolveSchemata, args(node))

    Req.Test.stub(Schemata, fn _conn -> flunk("the stored links are fetched again") end)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#node-schemata a", "Magnets")

    assert has_element?(
             view,
             ~s|#system-tree-mag a[href="https://git.example.org/magnets/-/blob/main/ps.yaml#L3"]|
           )
  end

  test "a recorded node without stored links queues its job when shown, and shows them when done" do
    serve(%{"magnets.yaml" => @repo, "ps.yaml" => @ps})
    node = store_node(repo_url())
    # as stored before there was this job
    SecantService.Repo.delete_all(Oban.Job)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#schemata-loading")
    assert_enqueued(worker: ResolveSchemata, args: args(node))

    perform_job(ResolveSchemata, args(node))

    refute has_element?(view, "#schemata-loading")
    assert has_element?(view, "#node-schemata a", "Magnets")
  end

  test "a retry comes after a failure has left the cache, so it asks the repository again" do
    for attempt <- 1..4 do
      assert ResolveSchemata.backoff(%Oban.Job{attempt: attempt, max_attempts: 5}) * 1000 >
               Schemata.failure_ttl_ms()
    end
  end

  test "showing a node twice queues its job once" do
    node = store_node(repo_url())
    SecantService.Repo.delete_all(Oban.Job)

    AshOban.run_trigger(node, :resolve_schemata)
    AshOban.run_trigger(node, :resolve_schemata)

    assert [_job] = all_enqueued(worker: ResolveSchemata)
  end

  test "filling in the links keeps updated_at, which times the retention" do
    serve(%{"magnets.yaml" => @repo, "ps.yaml" => @ps})
    node = store_node(repo_url())

    perform_job(ResolveSchemata, args(node))

    stored = SecNodes.get_sec_node!(node.uuid)
    assert stored.schemata
    assert stored.updated_at == node.updated_at
  end

  test "a change made while the repositories load keeps its updated_at" do
    node = store_node(repo_url())
    test = self()

    Req.Test.stub(Schemata, fn conn ->
      if Path.basename(conn.request_path) == "ps.yaml" do
        send(test, {:loading, self()})
        receive do: (:go -> :ok)
        Plug.Conn.send_resp(conn, 200, @ps)
      else
        Plug.Conn.send_resp(conn, 200, @repo)
      end
    end)

    job = Task.async(fn -> perform_job(ResolveSchemata, args(node)) end)
    assert_receive {:loading, stub}, 5_000
    {:ok, toggled} = SecNodes.toggle_sec_node_favourite(node)
    send(stub, :go)
    Task.await(job)

    stored = SecNodes.get_sec_node!(node.uuid)
    assert stored.schemata
    assert stored.updated_at == toggled.updated_at
  end

  test "the last attempt and its error handler ask the repository once" do
    requests = :counters.new(1, [])

    Req.Test.stub(Schemata, fn conn ->
      :counters.add(requests, 1, 1)
      Plug.Conn.send_resp(conn, 503, "busy")
    end)

    node = store_node(repo_url())
    perform_job(ResolveSchemata, args(node), attempt: 5, max_attempts: 5)

    assert [%{ok?: false}] = (node |> stored() |> Schemata.load()).repositories
    assert :counters.get(requests, 1) == 1
  end
end
