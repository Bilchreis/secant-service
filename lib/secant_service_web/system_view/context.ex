defmodule SecantServiceWeb.SystemView.Context do
  @moduledoc """
  The one assign of a system view's body, `sys`: the matched system, the modules
  of its roles, the values the view reads, and the state of the page. The widgets
  (`SecantServiceWeb.SystemView.Widgets`) read it; a body of its own may use

    * `mode`: `:live` or `:historical`.
    * `shown_at`: the time shown in a historical view (Unix ms), and `range` the
      `{start, end}` of the session or run.
    * `values`: `%{{role_path, parameter} => processed}` in the shape of
      `SecantService.NodeValues.process_data_report/3`, live or recorded; without
      a key for a parameter that has no value yet.
    * `writes`: the state of the last write or run per target: `{:pending, ref}`,
      `{:ok, summary}` or `{:error, message}`.
    * `drafts`: what is typed per target, `%{text: text, error: message | nil}`.

  For these, ask the function instead:

    * `nodes`: `node/2`. In a distributed system `%{role_path => node}`, as
      `%{node_id:, host:, port:, uuid:, equipment_id:}`; empty when all modules
      are on `node`.
    * `writable?`, `offline`, `locked?`:
      `SecantServiceWeb.SystemView.Widgets.writable?/2`. `writable?` is whether any
      node of a live view is connected. `offline` has the role paths whose node is
      not, while others are, or was not recorded at the time shown. `locked?` is
      whether the system is in conflict
      (`SecantServiceWeb.DistributedSystems.lock/3`).
    * `absent`: `SecantServiceWeb.SystemView.Widgets.part_state/2`. The declared
      role paths that lead to no module: `:expected`, `:optional`, or
      `{:left, equipment_id}` for one that went with that node.
    * `subsystems`: `SecantServiceWeb.SystemView.Widgets.subsystem_url/2`. The
      URLs of the views of subsystems, by role path.

  `poll_intervals` has the positive `pollinterval`s in ms by role path, for when a
  live value counts as stale, and `location` is the prefix of the DOM ids.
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
            shown_at: nil,
            range: nil,
            writes: %{},
            drafts: %{},
            location: "sv",
            nodes: %{},
            offline: MapSet.new(),
            locked?: false,
            absent: %{},
            subsystems: %{}

  @typedoc """
  The key of a module on the page: its name, or `{uuid, name}` in a distributed
  system, where two nodes can have modules of one name.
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
          shown_at: integer() | nil,
          range: {integer(), integer()} | nil,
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
  The context for a view match of the stored session `node`, without values.
  `:mode` is the only option.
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
  As `new/3` for a distributed system (`SecantServiceWeb.DistributedSystems.view/3`),
  with `node` as the page's stand-in for the whole.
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
  def node(sys, role), do: Map.get(sys.nodes, role, sys.node)

  def session(sys, role), do: Map.get(node(sys, role), :uuid)

  def module_key(sys, role, name) do
    case sys.nodes do
      %{^role => %{uuid: uuid}} -> {uuid, name}
      _ -> name
    end
  end

  @doc "Whether the system is in conflict, and nothing but `stop` is sent."
  def locked?(sys), do: sys.locked?

  @doc "Whether the node of `role` is connected, in a live view."
  def online?(sys, role), do: sys.writable? and not MapSet.member?(sys.offline, role)

  def location(uuid, local_name), do: "sv-#{uuid}-#{Base.encode16(local_name, case: :lower)}"
end
