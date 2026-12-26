defmodule SecantServiceWeb.RecordedSystems do
  @moduledoc """
  The list of the systems that were recorded, worked out from what
  `SecantService.RecordedSystems` reads. Everything here is pure.

  A system of one node is the same as long as the node's equipment id and the
  system's local name are, and has a recording per session. A distributed
  system has one per run (`SecantServiceWeb.SystemView.Runs`). The sessions
  that contributed to one are no recordings of their node's system of that
  name.

  Times are Unix milliseconds.
  """
  use SecantServiceWeb, :verified_routes

  alias SecantService.PlotDB.Gaps
  alias SecantService.RecordedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Runs

  @typedoc """
  A system of the node with that equipment id, or address without one, or a
  distributed one by its root name.
  """
  @type key :: {{:node, String.t()}, String.t()} | {:distributed, String.t()}

  @typedoc """
  A session (`uuid`) or a run (`nodes`, the names of those recorded in it).
  `stop` is now for one that goes on, and nil for a session of which only its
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
  A row of the list, its `recordings` newest first. `references` are those of
  a distributed system and its subsystems in its last run, and
  empty without one.
  """
  @type system :: %{
          key: key(),
          name: String.t(),
          reference: String.t(),
          nodes: [String.t()],
          recordings: [recording()],
          references: [%{system: String.t(), version: non_neg_integer()}]
        }

  @typedoc "`contributed`: the roots of the distributed systems that a session contributed to."
  @type t :: %{systems: [system()], contributed: %{Ecto.UUID.t() => [String.t()]}}

  @doc """
  The systems in the order of the list: those being recorded, then by the end
  of the last recording, the latest first, then those without any, and by name
  where that is the same.
  """
  @spec list(RecordedSystems.stored(), integer()) :: t()
  def list(stored, now) do
    contributed =
      stored.contributions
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

  # the greater, the later
  defp age(recording), do: {recording.recording?, ended(recording), recording.start}

  ## Systems of one node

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

  # Module names are not read for the list: they only matter where a module and
  # a system of one node have the same name, which RFC-104 forbids.
  defp top_level(systems), do: systems |> declaring() |> SecantService.Systems.tree()
  defp declaring(systems), do: %{custom_properties: %{"systems" => systems}, modules: []}

  defp reference(%{system: system, version: version}), do: "#{system}:#{version}"

  @doc "The roots of the distributed systems that the session `uuid` contributed to."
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

  ## Distributed systems

  defp distributed(stored, contributed, now) do
    spans =
      stored.contributions |> Enum.filter(& &1.started_at) |> Enum.group_by(& &1.root)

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

  # what the sessions of `run` declare under `root`, and not their other systems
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

  ## Views

  @typedoc """
  What tells which view opens for a system of a session: the systems it
  declares, and the names of those with a view.
  """
  @type views :: %{node: map(), views: %{String.t() => true}}

  @doc "The `t:views/0` of a session (`SecantService.RecordedSystems.descriptions/1`)."
  @spec views(map()) :: views()
  def views(description) do
    systems = get_in(description, [:custom_properties, "systems"])
    names = if is_map(systems), do: systems, else: %{}

    %{
      node: %{
        custom_properties: %{"systems" => systems},
        # a module only counts here where a system has its name
        modules:
          for(%{name: name} <- description.modules, is_map_key(names, name), do: %{name: name})
      },
      views: description |> Systems.views() |> Map.new(fn {name, _match} -> {name, true} end)
    }
  end

  @doc """
  The system that opens for the top-level system `name` of a session: itself,
  or its first subsystem with a view, or nil. `parts` are the roots of the
  distributed systems the session contributed to: what these share with
  another system belongs to that one.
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

  ## Addresses

  @doc "The page of the list with the row of the system `key` open, if any."
  @spec path(key() | nil) :: String.t()
  def path(nil), do: ~p"/browse/systems"
  def path({:distributed, root}), do: ~p"/browse/systems?#{[system: root]}"
  def path({{:node, node}, name}), do: ~p"/browse/systems?#{[system: name, node: node]}"

  @doc """
  The row that lists the system `name` of a session: that of the top-level
  system containing it, which is the distributed one when the session
  contributed to it. `node` is the stored session, and `parts` are the roots it
  contributed to. nil when it declares no such system.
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

  # as `SecantService.RecordedSystems` names it
  defp node_name(%{equipment_id: id, host: host, port: port}) when id in [nil, ""],
    do: "#{host}:#{port}"

  defp node_name(node), do: node.equipment_id

  @doc "The system that the `params` of an address name (`path/1`)."
  @spec key(map()) :: key() | nil
  def key(%{"system" => name, "node" => node}) when is_binary(name) and is_binary(node),
    do: {{:node, node}, name}

  def key(%{"system" => _, "node" => _}), do: nil
  def key(%{"system" => root}) when is_binary(root), do: {:distributed, root}
  def key(_params), do: nil
end
