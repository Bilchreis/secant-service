defmodule SecantServiceWeb.SystemView.Context do
  @moduledoc """
  The one assign of a system view's body, `sys`: the matched system, the
  modules of its roles, every value the view reads, and the page state the
  widgets (`SecantServiceWeb.SystemView.Widgets`) need.

    * `values`: `%{{role_path, parameter} => processed}` in the shape of
      `SecantService.NodeValues.process_data_report/3`, live or recorded
      alike; a missing key is a parameter without a value yet.
    * `poll_intervals`: `%{role_path => pollinterval_ms}` for matched role
      modules with a positive `pollinterval`, used for live staleness thresholds.
    * `mode`: `:live` or `:historical`; `at` the time of the shown state in
      a historical view (Unix ms), which its plots mark and follow, and
      `span` the session's `{start, end}` there, which bounds their time axes.
    * `writable?`: whether writes can be sent now (a live view of a connected,
      initialised node).
    * `writes`: the send state per write target, `{:pending, ref}`,
      `{:ok, summary}` or `{:error, message}`.
    * `drafts`: text typed per target and its validation error,
      `%{text: text, error: message | nil}`.
    * `location`: the prefix of every widget's DOM id on this page.
    * `nodes`: `%{role_path => node}` in a system spread over several nodes
      (`SecantService.Systems.Distributed`), the node of each role's module as
      `%{node_id:, host:, port:, uuid:, equipment_id:}`; empty when all are
      on `node`. Read it with `node/2`.
    * `offline`: the role paths whose node is not connected while others of
      the system are, or in a historical view those whose node was not recorded
      at the time shown; `writable?` says whether any is, so ask
      `SecantServiceWeb.SystemView.Widgets.writable?/2` for a role.
    * `locked?`: whether the system is in conflict
      (`SecantServiceWeb.DistributedSystems.lock/3`): nothing but `stop` is
      sent then.
    * `absent`: the declared role paths that lead to no module, each with why
      it is shown as it is: `:expected`, `:optional`, or `{:left, node}` for
      one that the node of this equipment id provided until it left. Read it
      with `SecantServiceWeb.SystemView.Widgets.part_state/2`.
    * `subsystems`: the addresses of the views of subsystems, by role path.
      Read them with `SecantServiceWeb.SystemView.Widgets.subsystem_path/2`.

  A LiveView component that a body renders may read `writes` and `drafts`
  too, for the commands it runs with
  `SecantServiceWeb.SystemView.run_command/4`.
  """

  alias SecantService.Acquisition

  defstruct system: %{},
            modules: %{},
            acquisition_sources: %{},
            activity_sources: %{},
            reads: %{},
            commands: %{},
            plots: %{},
            values: %{},
            poll_intervals: %{},
            mode: :live,
            writable?: false,
            node: %{},
            at: nil,
            span: nil,
            writes: %{},
            drafts: %{},
            location: "sv",
            nodes: %{},
            offline: MapSet.new(),
            locked?: false,
            absent: %{},
            subsystems: %{}

  @typedoc """
  What names a module on the page: its name, or `{uuid, name}` in a system
  spread over several nodes, where two nodes can have modules of one name.
  """
  @type module_key :: String.t() | {String.t(), String.t()}

  @type t :: %__MODULE__{
          system: map(),
          modules: %{String.t() => struct()},
          acquisition_sources: %{module_key() => map()},
          activity_sources: %{module_key() => map()},
          reads: %{String.t() => [String.t()]},
          commands: %{String.t() => [String.t()]},
          plots: %{String.t() => struct() | nil},
          values: %{{String.t(), String.t()} => map() | nil},
          poll_intervals: %{String.t() => pos_integer()},
          mode: :live | :historical,
          writable?: boolean(),
          node: map(),
          at: integer() | nil,
          span: {integer(), integer()} | nil,
          writes: map(),
          drafts: map(),
          location: String.t(),
          nodes: %{String.t() => map()},
          offline: MapSet.t(String.t()),
          locked?: boolean(),
          absent: %{String.t() => :expected | :optional | {:left, String.t()}},
          subsystems: %{String.t() => String.t()}
        }

  @doc """
  The context for a view match (`SecantServiceWeb.Systems.views/1`) of a
  session `node`, with no values and nothing written yet.
  """
  def new(match, node, opts \\ []) do
    %__MODULE__{
      system: Map.take(match, [:local_name, :system, :version, :description]),
      modules: match.modules,
      acquisition_sources: Acquisition.sources_by_module(Map.get(node, :modules, [])),
      activity_sources: Acquisition.activity_sources(Map.get(node, :modules, [])),
      reads: match.reads,
      commands: match.commands,
      plots: match.plots,
      absent: Map.get(match, :absent, %{}),
      mode: Keyword.get(opts, :mode, :live),
      node: %{host: node.host, port: node.port, uuid: node.uuid},
      location: location(node.uuid, match.local_name)
    }
  end

  @doc """
  The context for a view match of a distributed system: `match.nodes` has
  the node of every role and `match.sources` what the plots need of its
  nodes (`SecantServiceWeb.DistributedSystems.view/3`); `node` is the page's
  stand-in for the whole (`host`, `port`, `uuid`).
  """
  def new_distributed(match, node, opts \\ []) do
    %{
      new(match, node, opts)
      | nodes: match.nodes,
        acquisition_sources: match.sources.acquisition,
        activity_sources: match.sources.activity
    }
  end

  @doc "The node of the module in `role`."
  def node(sys, role), do: Map.get(Map.get(sys, :nodes, %{}), role, sys.node)

  @doc "The session (uuid) of the node of `role`, which writes and commands name."
  def session(sys, role), do: Map.get(node(sys, role), :uuid)

  @doc "The key of the module `name` on the node of `role` (`t:module_key/0`)."
  def module_key(sys, role, name) do
    case Map.get(sys, :nodes, %{}) do
      %{^role => %{uuid: uuid}} -> {uuid, name}
      _ -> name
    end
  end

  @doc "Whether the system is in conflict, and nothing but `stop` is sent."
  def locked?(sys), do: Map.get(sys, :locked?, false)

  @doc "Whether the node of `role` is connected, in a live view."
  def online?(sys, role),
    do: sys.writable? and not MapSet.member?(Map.get(sys, :offline, MapSet.new()), role)

  @doc "The DOM id prefix of a view: the session and the local system name."
  def location(uuid, local_name), do: "sv-#{uuid}-#{Base.encode16(local_name, case: :lower)}"
end
