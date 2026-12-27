defmodule SecantServiceWeb.SystemView.History.Session do
  @moduledoc "The history of one system in one recorded session."
  @behaviour SecantServiceWeb.SystemView.History.Source

  use SecantServiceWeb, :verified_routes

  require Logger

  alias SecantService.DistributedSystems
  alias SecantService.PlotDB.Gaps
  alias SecantService.SecNodes
  alias SecantService.Topics
  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SystemNav
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History

  # `roots`: the distributed systems whose part of this session the system is,
  # with their number of nodes
  defstruct [:uuid, :local_name, :equipment_id, :address, :node_id, roots: []]

  @impl true
  def open(%{"uuid" => uuid, "local_name" => local_name}) do
    case SecNodes.get_sec_node(uuid) do
      {:ok, node} -> open(node, local_name, DistributedSystems.roots_of_session(uuid))
      _ -> {:error, :not_found, %{}}
    end
  end

  # `roots` are the distributed systems it contributed to
  defp open(%{uuid: uuid} = node, local_name, roots) do
    views = Systems.views(node)
    parts = Enum.map(roots, &elem(&1, 0))
    back = RecordedSystems.row_of(node, local_name, parts)

    with {:view, match} when match != nil <- {:view, views[local_name]},
         {:spans, {:ok, spans}} <- {:spans, spans_reader().(uuid)} do
      slots = History.slots(match)
      ids = History.ids(slots)
      last = SecNodes.latest_readings(ids)

      covered = Gaps.from_spans(spans, System.os_time(:millisecond))

      first_ms =
        case covered do
          {nil, _} -> ids |> SecNodes.first_readings() |> newest_or_oldest(&Enum.min/1)
          _ -> nil
        end

      case History.range(covered, first_ms, newest_or_oldest(last, &Enum.max/1)) do
        :nothing ->
          {:error, :nothing_recorded, %{back: back}}

        range ->
          sys = %{
            Context.new(match, node, mode: :historical)
            | span: {range.start, range.end},
              subsystems: subsystem_paths(node, local_name, views)
          }

          {:ok,
           %{
             source: source(node, local_name, roots),
             back: back,
             range: range,
             at: range.end,
             readings: last,
             view: %{
               match: match,
               pages: Systems.view_pages(match),
               reason: nil,
               sys: sys,
               slots: slots,
               ids: ids,
               away: [],
               entry: entry(node, local_name, views, parts)
             }
           }}
      end
    else
      {:spans, error} ->
        Logger.warning("system history: could not read the recording spans: #{inspect(error)}")
        {:error, :unreadable, %{back: back}}

      {:view, nil} ->
        {:error, :no_view, %{back: back, lacking: Systems.lacking(node, local_name)}}
    end
  end

  defp entry(node, local_name, views, parts) do
    address = "#{node.host}:#{node.port}"

    address
    |> SystemNav.node_entries(node, views, SystemNav.connection(nil, nil), parts)
    |> SystemNav.current(address, local_name)
  end

  defp source(node, local_name, roots) do
    source = %__MODULE__{
      uuid: node.uuid,
      local_name: local_name,
      equipment_id: node.equipment_id,
      roots: Enum.filter(roots, fn {root, _nodes} -> part?(node, root, local_name) end)
    }

    if is_binary(node.host) and is_integer(node.port) do
      node_id = {String.to_charlist(node.host), node.port}
      %{source | node_id: node_id, address: Topics.node_address(node_id)}
    else
      source
    end
  end

  defp part?(node, root, local_name) do
    local_name == root or
      local_name in Map.values(SecantService.Systems.subsystem_paths(node, root))
  end

  # the subsystems' historical views in this recording, by role path
  defp subsystem_paths(node, local_name, views) do
    for {role_path, name} <- SecantService.Systems.subsystem_paths(node, local_name),
        is_map_key(views, name),
        into: %{},
        do: {role_path, ~p"/browse/node/#{node.uuid}/systems/#{name}"}
  end

  defp newest_or_oldest(readings, _pick) when map_size(readings) == 0, do: nil

  defp newest_or_oldest(readings, pick),
    do:
      readings
      |> Map.values()
      |> Enum.map(&DateTime.to_unix(&1.timestamp, :millisecond))
      |> pick.()

  @impl true
  def read(_source, %{ids: ids} = view, t) do
    reader = History.reader(view[:known])
    fn -> reader.(ids, t) end
  end

  @impl true
  def shown(view, readings), do: {view, readings}

  @impl true
  def covers?(_source, _params), do: true

  @impl true
  def layout(_source, range, interval),
    do: SecantServiceWeb.SessionInterval.clip(range, interval)

  @impl true
  def lanes(_source, _range, _interval), do: []

  @impl true
  def follow(_source), do: Phoenix.PubSub.subscribe(:secant_client_pubsub, "state_change")

  # Whether a client of the session's node is connected and initialised now;
  # one busy in its handshake counts as not connected rather than holding up
  # the page.
  @impl true
  def live(%{node_id: nil}), do: nil

  def live(%{node_id: node_id} = source) do
    if match?(
         {:ok, %{state: :initialized}},
         SecantService.NodeControl.client_state(node_id, 200)
       ),
       do: live_path(source)
  end

  @impl true
  def live(%{address: address} = source, {:state_change, address, state}, _live)
      when is_binary(address),
      do: if(Map.get(state, :state) == :initialized, do: live_path(source))

  def live(_source, _message, live), do: live

  defp live_path(source), do: SystemNav.view_path(source.address, source.local_name)

  defp spans_reader do
    Application.get_env(:secant_service, :system_view_spans_reader, &SecNodes.spans_of_session/1)
  end
end
