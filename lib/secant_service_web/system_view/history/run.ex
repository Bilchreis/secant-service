defmodule SecantServiceWeb.SystemView.History.Run do
  @moduledoc """
  The history of a system spread over several nodes, one run of it at a time
  (`SecantServiceWeb.SystemView.Runs`): assembled, at each time, from the
  stored descriptions of the sessions its nodes had then.

  The descriptions are read only when the choice of sessions changes. The view
  keeps those of the sessions on screen, and the roles of every session seen,
  which is all that the choice needs.
  """
  @behaviour SecantServiceWeb.SystemView.History.Source

  require Logger

  alias SecantService.DistributedSystems, as: Records
  alias SecantService.SecNodes
  alias SecantService.Systems.Distributed
  alias SecantService.Topics
  alias SecantServiceWeb.DistributedSystems
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.Runs

  # `runs`: all of them, newest first, as `%{start:, end:, nodes: [name]}`;
  # `run` is the one on screen, with its spans
  defstruct [:path, :root, :run, runs: []]

  @impl true
  def open(%{"path" => path} = params) do
    root = DistributedSystems.root(path)

    case Records.recordings(root) do
      {:ok, [_ | _] = recordings} -> {:ok, open(path, root, recordings, params)}
      {:ok, []} -> {:error, :never_recorded}
      {:error, :unknown} -> {:error, :unknown_system}
      {:error, error} -> unreadable(error)
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ash.Error.Unknown] ->
      unreadable(error)
  end

  defp open(path, root, recordings, params) do
    runs = Runs.divide(recordings, System.os_time(:millisecond))
    run = Runs.at(runs, History.time(params))

    source = %__MODULE__{
      path: path,
      root: root,
      run: run,
      runs: runs |> Enum.map(&summary/1) |> Enum.reverse()
    }

    range = Runs.range(run)
    {_interval, t} = History.choice(params, range)
    at = t || range.end
    nothing = %{key: nil, nodes: %{}, roles: %{}, ids: []}
    {view, readings} = shown(nothing, read(source, nothing, at).())
    %{source: source, range: range, view: view, readings: readings, at: at}
  end

  defp unreadable(error) do
    Logger.warning("system history: could not read the recordings: #{inspect(error)}")
    {:error, :unreadable}
  end

  defp summary(run),
    do: %{start: run.start, end: run.end, nodes: Enum.map(run.nodes, &elem(&1, 0))}

  @impl true
  def read(%{run: run, root: root, path: path}, view, t) do
    {candidates, later} = Runs.candidates(run, t)
    %{ids: ids, key: key} = view

    chosen =
      if Enum.all?(Runs.asked(candidates), &is_map_key(view.roles, &1)),
        do: Runs.choose(candidates, &view.roles[&1])

    if chosen != nil and key(chosen) == key do
      away = away(chosen, later)
      off = off(chosen)
      reader = History.reader(view[:known])
      fn -> {:same, away, off, reader.(ids, t)} end
    else
      reader = History.reader()
      kept = Map.take(view, [:nodes, :roles])
      span = {run.start, run.end}

      fn ->
        view = assemble(kept, candidates, later, root, path, span)
        {:new, view, reader.(view.ids, t)}
      end
    end
  end

  @impl true
  def shown(view, {:same, away, off, readings}),
    do: {%{view | away: away, sys: put_offline(view.sys, off)}, readings}

  def shown(_view, {:new, view, readings}), do: {view, readings}

  ## The view of a choice of sessions

  defp key(chosen), do: chosen |> Enum.map(& &1.uuid) |> Enum.sort()
  defp off(chosen), do: for(%{recorded?: false, uuid: uuid} <- chosen, do: uuid)

  defp away(chosen, later) do
    off = for %{recorded?: false, name: name} <- chosen, do: {name, :off}
    Enum.sort(off ++ Enum.map(later, &{&1, :later}))
  end

  defp put_offline(nil, _off), do: nil

  defp put_offline(sys, off) do
    roles = for {role, %{uuid: uuid}} <- sys.nodes, uuid in off, into: MapSet.new(), do: role
    %{sys | offline: roles}
  end

  defp assemble(kept, candidates, later, root, path, span) do
    {chosen, kept} = settle(kept, candidates, root)
    nodes = Map.take(kept.nodes, Enum.map(chosen, & &1.uuid))

    {match, reason, assembly} = nodes |> Map.values() |> match(root, path)
    slots = if match, do: History.slots(match), else: []

    %{
      key: key(chosen),
      nodes: nodes,
      roles: kept.roles,
      match: match,
      body: match && Systems.view_body(match),
      reason: reason,
      sys: match && match |> context(assembly, span) |> put_offline(off(chosen)),
      slots: slots,
      ids: History.ids(slots),
      away: away(chosen, later)
    }
  end

  # The sessions chosen from `candidates`, with their descriptions and the
  # roles of all that the choice asks for. A run can have hundreds of those, so
  # their roles are read together, without the descriptions. A session that is
  # gone by now has no roles, and the choice is made again without it.
  defp settle(kept, candidates, root) do
    kept = put_roles(kept, Runs.asked(candidates), root)
    chosen = Runs.choose(candidates, &kept.roles[&1])

    case for(%{uuid: uuid} <- chosen, not is_map_key(kept.nodes, uuid), do: uuid) do
      [] -> {chosen, kept}
      uuids -> uuids |> Enum.reduce(kept, &load(&2, &1)) |> settle(candidates, root)
    end
  end

  defp put_roles(kept, uuids, root) do
    case Enum.reject(uuids, &is_map_key(kept.roles, &1)) do
      [] ->
        kept

      uuids ->
        roles = Map.merge(Map.new(uuids, &{&1, nil}), Records.roles(root, uuids))
        %{kept | roles: Map.merge(kept.roles, roles)}
    end
  end

  defp load(kept, uuid) do
    case SecNodes.get_sec_node!(uuid, not_found_error?: false) do
      nil ->
        put_in(kept.roles[uuid], nil)

      node ->
        put_in(kept.nodes[uuid], %{
          node_id: Distributed.node_id(node),
          node: DistributedSystems.trim(node),
          sources: DistributedSystems.sources(node)
        })
    end
  end

  defp assembly(parts, root) do
    parts
    |> Enum.map(&{&1.node_id, &1.node})
    |> Distributed.assemble()
    |> Enum.find(&(&1.root == root))
  end

  defp match(parts, root, path) do
    case assembly(parts, root) do
      nil ->
        {nil, :no_view, nil}

      assembly ->
        problems = Distributed.clashes(assembly)
        assembly = assembly |> Map.put(:problems, problems) |> Map.put(:sources, sources(parts))

        cond do
          problems != [] -> {nil, {:problems, problems}, assembly}
          match = DistributedSystems.view(assembly, path) -> {match, nil, assembly}
          lacking = Systems.lacking(assembly.node, path) -> {nil, {:lacking, lacking}, assembly}
          true -> {nil, :no_view, assembly}
        end
    end
  end

  defp sources(parts) do
    for %{sources: sources} <- parts, reduce: %{acquisition: %{}, activity: %{}} do
      acc -> Map.merge(acc, sources, fn _kind, a, b -> Map.merge(a, b) end)
    end
  end

  defp context(match, assembly, span) do
    page = %{host: DistributedSystems.address(), port: nil, uuid: "distributed"}
    views = Systems.views(assembly.node)

    subsystems =
      for {role_path, path} <-
            SecantService.Systems.subsystem_paths(assembly.node, match.local_name),
          is_map_key(views, path),
          into: %{},
          do: {role_path, SystemNav.history_path(path)}

    %{
      Context.new_distributed(match, page, mode: :historical)
      | span: span,
        subsystems: subsystems
    }
  end

  ## The page around it

  @doc "The address of the page, with a `query`."
  def path(%{path: path}, query), do: SystemNav.history_path(path, query)

  @impl true
  def covers?(%{run: run, runs: runs}, params),
    do: runs |> Enum.reverse() |> Runs.at(History.time(params)) |> Map.get(:start) == run.start

  @impl true
  def layout(%{run: run}, range, interval) do
    %{
      range: range |> SessionInterval.clip(interval) |> Runs.drawn(),
      lanes: Runs.lanes(run, SessionInterval.bounds(interval, range))
    }
  end

  @impl true
  def follow(_source),
    do: Phoenix.PubSub.subscribe(SecantService.PubSub, Topics.distributed_systems())

  @impl true
  def live(%{root: root, path: path}) do
    with {:ok, listed, _assembly} <- DistributedSystems.fetch(root),
         true <- Enum.any?(listed.contributors, & &1.connected?) do
      SystemNav.view_path(DistributedSystems.address(), path)
    else
      _ -> nil
    end
  end

  @impl true
  def live(source, :distributed_systems, _live), do: live(source)
  def live(_source, _message, live), do: live
end
