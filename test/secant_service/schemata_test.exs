defmodule SecantService.SchemataTest do
  @moduledoc """
  Where a node's systems are defined: the schema repositories of its
  `schemata` property, each system linked to the line defining it.
  """
  # resolve/1 fetches in the cache server's tasks, which see the stub only
  # when it is shared
  use ExUnit.Case, async: false

  setup do
    Req.Test.set_req_test_to_shared()
    on_exit(fn -> Req.Test.set_req_test_to_private() end)
  end

  alias SecantService.Schemata

  @base "https://codebase.example.org/secop/nodebook/-/raw/main/schema/"
  @repo_url @base <> "nodebook.yaml"

  @repo """
  ---
  kind: Repository
  name: "Nodebook systems"
  version: 0
  link: https://codebase.example.org/secop/nodebook/-/tree/main/schema
  files:
    - gas_flow.yaml
    - missing.yaml
  systems:
    - MassFlowController:0
    - GasFlowCalibrator:0
    - Lost:1
  interfaces: []
  ---
  """

  @gas_flow """
  ---
  kind: System
  name: MassFlowController
  version: 0
  modules:
    flow:
      definition: Readable:1
  ---
  kind: Interface
  name: _Calibratable
  version: 0
  ---
  kind: System
  name: GasFlowCalibrator
  version: 0
  modules: {}
  """

  defp serve(files) do
    Req.Test.stub(Schemata, fn conn ->
      case Map.fetch(files, conn.request_path |> Path.basename()) do
        {:ok, body} -> Plug.Conn.send_resp(conn, 200, body)
        :error -> Plug.Conn.send_resp(conn, 404, "not found")
      end
    end)
  end

  test "links each system of a repository to the line defining it" do
    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => @gas_flow})

    repository = Schemata.fetch_repository(@repo_url)

    assert %{name: "Nodebook systems", ok?: true} = repository
    assert repository.link == "https://codebase.example.org/secop/nodebook/-/tree/main/schema"

    blob = "https://codebase.example.org/secop/nodebook/-/blob/main/schema/gas_flow.yaml"

    assert repository.systems["MassFlowController:0"] == %{
             url: blob <> "#L3",
             repository: "Nodebook systems"
           }

    assert repository.systems["GasFlowCalibrator:0"].url == blob <> "#L14"
    # listed, but in no file that loaded: the repository's page
    assert repository.systems["Lost:1"].url == repository.link
    # missing.yaml did not load
    refute repository.complete?
  end

  test "resolve merges repositories, the first listed winning, and caches them" do
    other = "kind: Repository\nname: Other\nsystems: [MassFlowController:0]\n"
    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => @gas_flow, "other.yaml" => other})
    # URLs of their own: the cache outlives the test
    tag = "?test=#{System.unique_integer([:positive])}"
    repo_url = @repo_url <> tag
    other_url = @base <> "other.yaml" <> tag

    index = Schemata.resolve([repo_url, other_url, @base <> "absent.yaml" <> tag])

    assert [%{ok?: true}, %{ok?: true}, %{ok?: false, systems: %{}}] = index.repositories
    assert Schemata.definition(index, "MassFlowController", 0).repository == "Nodebook systems"
    assert Schemata.definition(index, "MassFlowController", 1) == nil

    assert Schemata.definition(Schemata.resolve([other_url, repo_url]), "MassFlowController", 0).repository ==
             "Other"

    # served from the cache now
    Req.Test.stub(Schemata, &Plug.Conn.send_resp(&1, 500, ""))
    assert Schemata.resolve([repo_url]).repositories == [hd(index.repositories)]
  end

  test "a repository that failed is asked again by the next resolve" do
    for {file, status} <- [{"down.yaml", 503}, {"gone.yaml", 404}] do
      url = @base <> file <> "?test=#{System.unique_integer([:positive])}"

      Req.Test.stub(Schemata, &Plug.Conn.send_resp(&1, status, ""))
      assert [%{ok?: false}] = Schemata.resolve([url]).repositories

      serve(%{file => "kind: Repository\nname: Back\n"})
      assert [%{name: "Back"}] = Schemata.resolve([url]).repositories
    end
  end

  test "a repository with a file that may load later is asked again, one with a missing file is not" do
    repo = "kind: Repository\nname: Parts\nsystems: [A:0]\nfiles: [part.yaml]\n"
    requests = :counters.new(1, [])

    for {status, expected} <- [{503, 2}, {404, 1}] do
      :counters.put(requests, 1, 0)

      Req.Test.stub(Schemata, fn conn ->
        if Path.basename(conn.request_path) == "parts.yaml" do
          :counters.add(requests, 1, 1)
          Plug.Conn.send_resp(conn, 200, repo)
        else
          Plug.Conn.send_resp(conn, status, "")
        end
      end)

      url = @base <> "parts.yaml?test=#{System.unique_integer([:positive])}"
      for _ <- 1..2, do: assert([%{ok?: true}] = Schemata.resolve([url]).repositories)
      assert :counters.get(requests, 1) == expected
    end
  end

  test "concurrent resolves of one repository fetch it once" do
    test_pid = self()

    Req.Test.stub(Schemata, fn conn ->
      send(test_pid, {:fetching, self()})
      receive do: (:go -> :ok)
      Plug.Conn.send_resp(conn, 200, "kind: Repository\nname: Slow\n")
    end)

    url = @base <> "slow.yaml?test=#{System.unique_integer([:positive])}"
    tasks = Enum.map(1..5, fn _ -> Task.async(fn -> Schemata.resolve([url]) end) end)

    assert_receive {:fetching, stub}, 2_000

    SecantService.NodeFixtures.eventually(fn ->
      length(:sys.get_state(Schemata).waiting[url] || []) == 5
    end)

    send(stub, :go)
    results = Task.await_many(tasks)

    assert Enum.all?(results, &match?(%{repositories: [%{name: "Slow"}]}, &1))
    refute_received {:fetching, _}
  end

  test "fetches files once per canonical URL and only from the repository's own host" do
    repo = """
    kind: Repository
    files:
      - gas_flow.yaml
      - "gas_flow.yaml#top"
      - "https://CODEBASE.example.org/secop/nodebook/-/raw/main/schema/gas_flow.yaml"
      - ""
      - //evil.example/x.yaml
      - "https://evil.example/y.yaml"
    systems: [MassFlowController:0]
    """

    test_pid = self()

    Req.Test.stub(Schemata, fn conn ->
      send(test_pid, {:fetched, conn.host, Path.basename(conn.request_path)})

      case Path.basename(conn.request_path) do
        "nodebook.yaml" -> Plug.Conn.send_resp(conn, 200, repo)
        "gas_flow.yaml" -> Plug.Conn.send_resp(conn, 200, @gas_flow)
      end
    end)

    assert %{complete?: true} = Schemata.fetch_repository(@repo_url)

    assert_received {:fetched, "codebase.example.org", "nodebook.yaml"}
    assert_received {:fetched, "codebase.example.org", "gas_flow.yaml"}
    refute_received {:fetched, _, _}
  end

  test "a separator may carry a comment; a version that is no integer is no reference" do
    file = """
    --- # the controller
    kind: System
    name: MassFlowController
    version: 0
    --- # a calibrator with a version that is a string
    kind: System
    name: GasFlowCalibrator
    version: "1"
    """

    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => file})
    systems = Schemata.fetch_repository(@repo_url).systems

    assert systems["MassFlowController:0"].url =~ "gas_flow.yaml#L3"
    refute Map.has_key?(systems, "GasFlowCalibrator:1")
    # listed by the repository, but its definition was not read
    assert systems["GasFlowCalibrator:0"].url =~ "/-/tree/main/schema"
  end

  test "a file with a document that does not parse makes the repository incomplete" do
    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => @gas_flow <> "---\nkey: [unclosed\n"})
    repository = Schemata.fetch_repository(@repo_url)

    refute repository.complete?
    assert repository.systems["MassFlowController:0"].url == repository.link
  end

  test "systems defined in the repository file itself, and content on a document start line" do
    repo = """
    kind: Repository
    name: Inline
    files: []
    systems: [PowerSupply:0, Magnet:1]
    --- {kind: System, name: Magnet, version: 1}
    ---
    kind: System
    name: PowerSupply
    version: 0
    """

    serve(%{"nodebook.yaml" => repo})
    repository = Schemata.fetch_repository(@repo_url)

    blob = "https://codebase.example.org/secop/nodebook/-/blob/main/schema/nodebook.yaml"
    assert repository.complete?
    assert repository.systems["PowerSupply:0"].url == blob <> "#L8"
    assert repository.systems["Magnet:1"].url == blob <> "#L5"
  end

  test "a file is not followed when it redirects" do
    Req.Test.stub(Schemata, fn conn ->
      case Path.basename(conn.request_path) do
        "nodebook.yaml" ->
          Plug.Conn.send_resp(conn, 200, @repo)

        _ ->
          conn
          |> Plug.Conn.put_resp_header("location", "https://elsewhere.example/gas_flow.yaml")
          |> Plug.Conn.send_resp(302, "")
      end
    end)

    repository = Schemata.fetch_repository(@repo_url)
    refute repository.complete?
    assert repository.systems["MassFlowController:0"].url == repository.link
  end

  test "repeated file entries do not crowd out other files" do
    repo =
      "kind: Repository\nsystems: [MassFlowController:0]\nfiles: [" <>
        String.duplicate("missing.yaml, ", 300) <> "gas_flow.yaml]\n"

    serve(%{"nodebook.yaml" => repo, "gas_flow.yaml" => @gas_flow})

    assert Schemata.fetch_repository(@repo_url).systems["MassFlowController:0"].url =~
             "gas_flow.yaml#L3"
  end

  test "a moved repository's files are read from where it is now" do
    Req.Test.stub(Schemata, fn conn ->
      case conn.request_path do
        "/old/nodebook.yaml" ->
          conn
          |> Plug.Conn.put_resp_header("location", "https://other.example/new/nodebook.yaml")
          |> Plug.Conn.send_resp(301, "")

        "/new/nodebook.yaml" ->
          Plug.Conn.send_resp(conn, 200, @repo)

        "/new/gas_flow.yaml" ->
          Plug.Conn.send_resp(conn, 200, @gas_flow)

        _ ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)

    repository = Schemata.fetch_repository("https://codebase.example.org/old/nodebook.yaml")

    assert repository.systems["MassFlowController:0"].url ==
             "https://other.example/new/gas_flow.yaml"
  end

  test "a repository on github.com/…/raw/ is read from raw.githubusercontent.com, its files too" do
    repo = "kind: Repository\nfiles: [ps.yaml]\nsystems: [PowerSupply:0]\n"

    Req.Test.stub(Schemata, fn conn ->
      case {conn.host, Path.basename(conn.request_path)} do
        {"github.com", "repo.yaml"} ->
          conn
          |> Plug.Conn.put_resp_header(
            "location",
            "https://raw.githubusercontent.com/Org/R/main/schema/repo.yaml"
          )
          |> Plug.Conn.send_resp(302, "")

        {"raw.githubusercontent.com", "repo.yaml"} ->
          Plug.Conn.send_resp(conn, 200, repo)

        {"raw.githubusercontent.com", "ps.yaml"} ->
          Plug.Conn.send_resp(conn, 200, "kind: System\nname: PowerSupply\nversion: 0\n")
      end
    end)

    repository = Schemata.fetch_repository("https://github.com/Org/R/raw/main/schema/repo.yaml")

    assert repository.systems["PowerSupply:0"].url ==
             "https://github.com/Org/R/blob/main/schema/ps.yaml#L2"
  end

  test "a file of many documents that each expand a lot is read" do
    # three levels of ten: about 10^4 nodes per document when expanded,
    # under the per-document limit, times a hundred documents
    level = fn n, value ->
      "a#{n}: &a#{n}\n" <> Enum.map_join(1..10, "\n", &"  k#{&1}: #{value}")
    end

    doc =
      Enum.join(
        ["kind: System", "name: Many", "version: 0", level.(0, "x")] ++
          for(n <- 1..3, do: level.(n, "*a#{n - 1}")),
        "\n"
      )

    file = Enum.map_join(1..5, "\n", fn _ -> "---\n" <> doc end)
    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => file})

    repository = Schemata.fetch_repository(@repo_url)

    assert repository.systems["Many:0"].url =~ "gas_flow.yaml#L"
  end

  test "dictionary references, tagged documents and documents that are no mapping" do
    repo = """
    kind: Repository
    files: [gas_flow.yaml]
    systems:
      - {definition: "MassFlowController:0", description: a controller}
    """

    file = """
    --- !!map {kind: System, name: MassFlowController, version: 0}
    --- "a note"
    """

    serve(%{"nodebook.yaml" => repo, "gas_flow.yaml" => file})
    repository = Schemata.fetch_repository(@repo_url)

    assert repository.complete?
    assert repository.systems["MassFlowController:0"].url =~ "gas_flow.yaml#L1"
  end

  test "a document whose aliases expand without bound does not parse" do
    # block style (flow mappings keep their aliases unexpanded): each level
    # ten times the one before, about 10^8 nodes at level 8
    level = fn n, value ->
      "a#{n}: &a#{n}\n" <> Enum.map_join(1..10, "\n", &"  k#{&1}: #{value}")
    end

    bomb =
      Enum.join(
        ["kind: System", "name: Bomb", "version: 0", level.(0, "x")] ++
          for(n <- 1..8, do: level.(n, "*a#{n - 1}")),
        "\n"
      )

    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => bomb})
    repository = Schemata.fetch_repository(@repo_url)

    refute repository.complete?
    refute Map.has_key?(repository.systems, "Bomb:0")
  end

  test "a body over the size limit is not read" do
    big = "kind: Repository\nsystems: [A:0]\n" <> String.duplicate("# padding\n", 30_000)
    serve(%{"nodebook.yaml" => big})

    assert %{ok?: false} = Schemata.fetch_repository(@repo_url)
  end

  test "a repository that does not load or is not one fails" do
    serve(%{"other.yaml" => "kind: System\nname: X\n", "bad.yaml" => ":\n  - ["})

    for file <- ~w(absent.yaml other.yaml bad.yaml) do
      assert %{ok?: false, systems: %{}} = Schemata.fetch_repository(@base <> file)
    end
  end

  test "reads and deduplicates only http(s) URLs from the schemata property" do
    url = "https://a.org/r.yaml"

    node = %{
      custom_properties: %{
        "schemata" => [
          url,
          url <> "#systems",
          "https://A.org/r.yaml",
          "https://a.org:443/r.yaml",
          "file:///etc/passwd",
          3
        ]
      }
    }

    assert Schemata.urls(node) == [url]

    assert Schemata.urls(%{custom_properties: %{schemata: "http://b.org/r.yaml"}}) == [
             "http://b.org/r.yaml"
           ]

    assert Schemata.urls(%{custom_properties: nil}) == []
  end

  test "browsable pages of raw files on GitHub and GitLab" do
    assert Schemata.browse_url(
             "https://raw.githubusercontent.com/Org/SECoP/refs/heads/master/schema/x.yaml",
             7
           ) == "https://github.com/Org/SECoP/blob/master/schema/x.yaml#L7"

    assert Schemata.browse_url("https://raw.githubusercontent.com/Org/SECoP/main/x.yaml", 2) ==
             "https://github.com/Org/SECoP/blob/main/x.yaml#L2"

    assert Schemata.browse_url(@base <> "gas_flow.yaml", 3) ==
             "https://codebase.example.org/secop/nodebook/-/blob/main/schema/gas_flow.yaml#L3"

    assert Schemata.browse_url("https://example.org/schema/x.yaml", 3) ==
             "https://example.org/schema/x.yaml"
  end

  test "a rate limited file stops the requests for the repository's later files" do
    files = for i <- 1..20, do: "f#{i}.yaml"
    repo = "kind: Repository\nname: Many\nsystems: [A:0]\nfiles: [#{Enum.join(files, ", ")}]\n"
    requests = :counters.new(1, [])
    test_pid = self()

    Req.Test.stub(Schemata, fn conn ->
      case Path.basename(conn.request_path) do
        "many.yaml" ->
          Plug.Conn.send_resp(conn, 200, repo)

        # held until a sibling hits 429
        "f1.yaml" ->
          :counters.add(requests, 1, 1)
          send(test_pid, {:f1, self()})
          receive do: (:go -> :ok)
          Plug.Conn.send_resp(conn, 200, "kind: System\nname: A\nversion: 0\n")

        _file ->
          :counters.add(requests, 1, 1)
          send(test_pid, :rate_limited)
          Plug.Conn.send_resp(conn, 429, "slow down")
      end
    end)

    task = Task.async(fn -> Schemata.fetch_repository(@base <> "many.yaml") end)
    assert_receive {:f1, f1_pid}, 2_000
    assert_receive :rate_limited, 2_000
    send(f1_pid, :go)

    repository = Task.await(task)

    assert %{ok?: true, complete?: false, retry?: true} = repository
    # those requested at once, not all 20
    assert :counters.get(requests, 1) <= 4
  end

  test "retryability: 404 is final; 503, :econnrefused, and :nxdomain may pass" do
    serve(%{"nodebook.yaml" => @repo, "gas_flow.yaml" => @gas_flow})
    assert %{complete?: false, retry?: false} = Schemata.fetch_repository(@repo_url)

    Req.Test.stub(Schemata, fn conn -> Plug.Conn.send_resp(conn, 503, "busy") end)
    assert %{ok?: false, retry?: true} = Schemata.fetch_repository(@repo_url)

    for reason <- [:econnrefused, :nxdomain] do
      Req.Test.stub(Schemata, &Req.Test.transport_error(&1, reason))
      assert %{ok?: false, retry?: true} = Schemata.fetch_repository(@base <> "#{reason}.yaml")
    end
  end

  test "strings that cannot be stored (a NUL) are dropped" do
    serve(%{"nul.yaml" => "kind: Repository\nname: \"Mag\\0nets\"\nsystems: [\"A\\0:0\", B:0]\n"})

    repository = Schemata.fetch_repository(@base <> "nul.yaml")

    assert %{ok?: true, name: nil} = repository
    assert Map.keys(repository.systems) == ["B:0"]
  end

  test "a redirect to a URL that cannot be stored is not followed" do
    Req.Test.stub(Schemata, fn conn ->
      if Path.basename(conn.request_path) == "moved.yaml" do
        conn
        |> Plug.Conn.put_resp_header("location", "/us" <> <<0xE9>> <> "r/repo.yaml")
        |> Plug.Conn.send_resp(302, "")
      else
        # followed, the repository would load
        Plug.Conn.send_resp(conn, 200, "kind: Repository\nname: Moved\nsystems: [A:0]\n")
      end
    end)

    assert %{ok?: false, retry?: false} = Schemata.fetch_repository(@base <> "moved.yaml")
  end

  test "the systems and files of every repository document in a file are merged" do
    two = """
    kind: Repository
    name: First
    systems: [A:0]
    files: [a.yaml]
    ---
    kind: Repository
    name: Second
    systems: [B:0]
    files: [b.yaml]
    """

    serve(%{
      "two.yaml" => two,
      "a.yaml" => "kind: System\nname: A\nversion: 0\n",
      "b.yaml" => "kind: System\nname: B\nversion: 0\n"
    })

    repository = Schemata.fetch_repository(@base <> "two.yaml")

    assert %{name: "First", complete?: true} = repository
    assert repository.systems["A:0"].url =~ "a.yaml#L2"
    assert repository.systems["B:0"].url =~ "b.yaml#L2"
  end
end
