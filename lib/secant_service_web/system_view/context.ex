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
            location: "sv"

  @type t :: %__MODULE__{
          system: map(),
          modules: %{String.t() => struct()},
          acquisition_sources: %{String.t() => map()},
          activity_sources: %{String.t() => map()},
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
          location: String.t()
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
      mode: Keyword.get(opts, :mode, :live),
      node: %{host: node.host, port: node.port, uuid: node.uuid},
      location: location(node.uuid, match.local_name)
    }
  end

  @doc "The DOM id prefix of a view: the session and the local system name."
  def location(uuid, local_name), do: "sv-#{uuid}-#{Base.encode16(local_name, case: :lower)}"
end
