defmodule SecantServiceWeb.RecordedSystems do
  @moduledoc """
  The list of the recorded systems, from what `SecantService.RecordedSystems` reads.

  A system of one node is known by the node's equipment id and its local name,
  and has a recording per session. A distributed system has one per run
  (`SecantServiceWeb.SystemView.Runs`); the sessions that contributed to it are
  no recordings of their node's system of that name.

  Times are Unix milliseconds.
  """
  use SecantServiceWeb, :verified_routes

  alias SecantService.NodeGroups
  alias SecantService.PlotDB.Gaps
  alias SecantService.RecordedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Runs

  @typedoc "`node` is an equipment id, or the address of a node without one."
  @type key :: {{:node, String.t()}, String.t()} | {:distributed, String.t()}

  @typedoc """
  A session (`uuid`) or a run (`nodes`, the names of those recorded in it).
  `stop` is now for one that goes on, and nil for a session of which only the
  start is known.
  """
  @type recording :: %{
          optional(:uuid) => Ecto.UUID.t(),
          optional(:nodes) => [String.t()],
          start: integer(),
          stop: integer() | nil,
          recording?: boolean()
        }

  @typedoc """
  A row of the list, its `recordings` newest first. `references` are the schemas
  of a distributed system and its subsystems in its last run, else empty.
  """
  @type system :: %{
          key: key(),
          name: String.t(),
          reference: String.t(),
          nodes: [String.t()],
          recordings: [recording()],
          references: [%{system: String.t(), version: non_neg_integer()}]
        }

  @type t :: %{systems: [system()], contributed: %{Ecto.UUID.t() => [String.t()]}}

  @doc """
  The systems in the order of the list: those being recorded, then by the end of
  the last recording, the latest first, then those without any; then by name.
  """
  @spec list(RecordedSystems.stored(), integer()) :: t()
  def list(stored, now) do
    contributed =
      stored.contributed_spans
      |> Enum.uniq_by(&{&1.uuid, &1.root})
      |> Enum.group_by(& &1.uuid, & &1.root)

    systems =
      own(stored.declarations, contributed, now) ++ distributed(stored, contributed, now)

    %{systems: Enum.sort_by(systems, &order/1), contributed: contributed}
  end

  defp order(%{key: key, name: name, recordings: recordings}) do
    {rank, ended} =
      case recordings do
        [] -> {2, 0}
        [%{recording?: true} | _] -> {0, 0}
        [last | _] -> {1, -ended(last)}
      end

    {rank, ended, SecantService.Systems.natural_key(name), key}
  end

  @doc "When a recording ended, or began when that is all that is known."
  def ended(recording), do: recording.stop || recording.start

  defp age(recording), do: {recording.recording?, ended(recording), recording.start}

  defp own(declarations, contributed, now) do
    declared =
      for %{name: node, systems: systems, sessions: sessions} <- declarations,
          recordings = Enum.map(sessions, &session(&1, now)),
          root <- top_level(systems),
          recordings = Enum.reject(recordings, &(root.local_name in roots(contributed, &1.uuid))),
          recordings != [],
          do: {{{:node, node}, root.local_name}, reference(root), recordings}

    for {key, groups} <- Enum.group_by(declared, &elem(&1, 0)) do
      {{:node, node}, name} = key

      {recordings, references} =
        groups
        |> Enum.flat_map(fn {_key, reference, recordings} ->
          Enum.map(recordings, &{&1, reference})
        end)
        |> Enum.sort_by(fn {recording, _reference} -> age(recording) end, :desc)
        |> Enum.unzip()

      %{
        key: key,
        name: name,
        reference: hd(references),
        nodes: [node],
        recordings: recordings,
        references: []
      }
    end
  end

  # Without the modules: they only matter where one has the name of a system, which RFC-104 forbids.
  defp top_level(systems), do: systems |> declaring() |> SecantService.Systems.tree()
  defp declaring(systems), do: %{custom_properties: %{"systems" => systems}, modules: []}

  defp reference(%{system: system, version: version}), do: "#{system}:#{version}"

  def roots(contributed, uuid), do: Map.get(contributed, uuid, [])

  defp session(%{started_at: nil} = session, _now) do
    start = History.to_ms(session.inserted_at)
    %{uuid: session.uuid, start: start, stop: nil, recording?: false}
  end

  defp session(session, now) do
    {_start, stop} = Gaps.interval(session, now)
    start = History.to_ms(session.began_at)

    %{
      uuid: session.uuid,
      start: start,
      stop: max(start, stop),
      recording?: session.ended_at == nil and stop >= now
    }
  end

  defp distributed(stored, contributed, now) do
    spans =
      stored.contributed_spans |> Enum.filter(& &1.started_at) |> Enum.group_by(& &1.root)

    declared =
      for %{systems: systems, sessions: sessions} <- stored.declarations,
          %{uuid: uuid} <- sessions,
          is_map_key(contributed, uuid),
          into: %{},
          do: {uuid, systems}

    for %{root: root} = system <- stored.remembered do
      runs = spans |> Map.get(root, []) |> Runs.divide(now)

      %{
        key: {:distributed, root},
        name: root,
        reference: reference(system),
        nodes: system.nodes,
        recordings: runs |> Enum.map(&run(&1, now)) |> Enum.sort_by(&age/1, :desc),
        references: runs |> List.last() |> references(root, declared)
      }
    end
  end

  defp run(run, now) do
    going_on? = fn span -> span.ended_at == nil and span.stop >= now end

    %{
      start: run.start,
      stop: run.end,
      nodes: Enum.map(run.nodes, &elem(&1, 0)),
      recording?: Enum.any?(run.nodes, fn {_name, spans} -> Enum.any?(spans, going_on?) end)
    }
  end

  defp references(nil, _root, _declared), do: []

  defp references(run, root, declared) do
    for uuid <- uuids(run),
        systems = declared[uuid],
        node = declaring(systems),
        names = [root | Map.values(SecantService.Systems.subsystem_paths(node, root))],
        entry <- SecantService.Systems.entries(node),
        entry.local_name in names,
        uniq: true,
        do: Map.take(entry, [:system, :version])
  end

  defp uuids(run),
    do: run.nodes |> Enum.flat_map(&elem(&1, 1)) |> Enum.map(& &1.uuid) |> Enum.uniq()

  @type views :: %{node: map(), views: %{String.t() => true}}

  @doc "The `t:views/0` of a session (`SecantService.RecordedSystems.descriptions/1`)."
  @spec views(map()) :: views()
  def views(description) do
    systems = get_in(description, [:custom_properties, "systems"])
    names = if is_map(systems), do: systems, else: %{}

    %{
      node: %{
        custom_properties: %{"systems" => systems},
        # only these count in `SystemNav.rows/3`
        modules:
          for(%{name: name} <- description.modules, is_map_key(names, name), do: %{name: name})
      },
      views: description |> Systems.views() |> Map.new(fn {name, _match} -> {name, true} end)
    }
  end

  @doc """
  The system that opens for the top-level system `name` of a session: itself, or
  its first subsystem with a view, or nil. `parts` are the roots of the
  distributed systems the session contributed to: what these share with another
  system belongs to that one.
  """
  @spec target(views(), String.t(), [String.t()]) :: String.t() | nil
  def target(%{node: node, views: views}, name, parts) do
    node
    |> SystemNav.rows(views, parts)
    |> Enum.find_value(fn row ->
      if row.view? and (row.local_name == name or List.first(row.ancestors) == name),
        do: row.local_name
    end)
  end

  @doc "The page of the list with the row of the system `key` open, if any."
  @spec path(key() | nil) :: String.t()
  def path(nil), do: ~p"/browse/systems"
  def path({:distributed, root}), do: ~p"/browse/systems?#{[system: root]}"
  def path({{:node, node}, name}), do: ~p"/browse/systems?#{[system: name, node: node]}"

  @doc """
  The row that lists the system `name` of the stored session `node`: that of its
  top-level system, which is the distributed one if its root is in `parts`, those
  the session contributed to. nil when the session declares no such system.
  """
  @spec row_of(map(), String.t(), [String.t()]) :: key() | nil
  def row_of(node, name, parts) do
    with %{} = row <- node |> SystemNav.rows(%{}, parts) |> Enum.find(&(&1.local_name == name)) do
      root = List.first(row.ancestors) || name

      if root in parts,
        do: {:distributed, root},
        else: {{:node, node_name(node)}, root}
    end
  end

  defp node_name(%{equipment_id: id, host: host, port: port}),
    do: NodeGroups.name(id, "#{host}:#{port}")

  @doc "The system that `path/1` was made for, from the `params` of its address."
  @spec key(map()) :: key() | nil
  def key(%{"system" => name, "node" => node}) when is_binary(name) and is_binary(node),
    do: {{:node, node}, name}

  def key(%{"system" => _, "node" => _}), do: nil
  def key(%{"system" => root}) when is_binary(root), do: {:distributed, root}
  def key(_params), do: nil
end
