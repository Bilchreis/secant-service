defmodule SecantServiceWeb.DashboardComponents do
  @moduledoc """
  Shared helpers of the node views: module grouping, ids, connection state.

  The components themselves are split by part of the page:
  `NodeTabs` (live node tabs and handshake), `NodeHeader`, `ModuleRail`,
  `ModuleGrid` (live cards) and `ModuleDetail` (inspector and data-browser
  panel). The live dashboard and the data browser share the header, the rail
  and the detail panel; the card grid is live only.

  Everything is rendered from the node's self-description, so none of these
  components may assume a particular module or parameter beyond what SECoP
  defines (`value`, `target`, `status`, `stop`, `go`). The one exception is a
  module bound to a role of a SECoP system with a definition in code
  (`SecantServiceWeb.Systems`): the system's schema guarantees more, and the
  role's card body and module plot may rely on it.
  """
  alias SecantService.Util

  @doc """
  Groups modules by their SECoP `group` property, ungrouped modules last.
  Returns `[{label, modules}]`.
  """
  def group_modules(modules) do
    {ungrouped, grouped} =
      modules
      |> Enum.sort_by(&natural_key(&1.name))
      |> Enum.group_by(& &1.group)
      |> Map.pop(nil, [])

    grouped =
      grouped
      |> Enum.sort_by(fn {group, _} -> String.downcase(group) end)
      |> Enum.map(fn {group, mods} -> {Util.display_name(group), mods} end)

    case ungrouped do
      [] -> grouped
      mods -> grouped ++ [{if(grouped == [], do: nil, else: "Ungrouped"), mods}]
    end
  end

  # "contr10" sorts after "contr9"
  defp natural_key(name) do
    ~r/(\d+)/
    |> Regex.split(String.downcase(name), include_captures: true, trim: true)
    |> Enum.map(fn part ->
      case Integer.parse(part) do
        {n, ""} -> {0, n, ""}
        _ -> {1, 0, part}
      end
    end)
  end

  @doc "Groups parameters or commands by their SECoP `group`, ungrouped first."
  def group_accessibles(accessibles) do
    {ungrouped, grouped} =
      accessibles
      |> Enum.group_by(& &1.group)
      |> Map.pop(nil, [])

    grouped = Enum.sort_by(grouped, fn {group, _} -> String.downcase(group) end)

    case ungrouped do
      [] -> grouped
      items -> [{nil, items} | grouped]
    end
  end

  @doc false
  def class_label(nil), do: "module"
  def class_label(class), do: class

  def node_id_str(node), do: "#{node.host}:#{node.port}"

  @doc "What a recording's state means to its reader."
  def recording_state_label(:active), do: "Live"
  def recording_state_label(:archived), do: "Finished"
  def recording_state_label(:trashed), do: "In trash"
  def recording_state_label(state), do: state |> to_string() |> String.capitalize()

  @doc "DOM/component id of a card's sparkline; the dashboard routes plot data to it."
  # The uuid changes with the description; a new id makes LiveView start the
  # component from scratch instead of keeping state for the old description.
  def sparkline_id(node, module_name),
    do: "spark:#{node.uuid}:#{node.host}:#{node.port}:#{module_name}"

  @doc "Combined connection state: :initialized (live), :paused or the raw disconnected state."
  def conn_state(%{state: :initialized, active: false}), do: :paused
  def conn_state(%{state: state}), do: state
  def conn_state(_), do: :disconnected

  @advanced_visibilities ~w(advanced expert admin 2 3)
  @advanced_param_names MapSet.new(~w(
    pollinterval
    _value_uncalibrated
    _target_calibrated
    _forward_calib_coeff
    _inverse_calib_coeff
    _forward_calibration_coefficients
    _inverse_calibration_coefficients
    _P_value
    _I_value
    _D_value
    _update_interval
    _looptime
    _use_cache
    _device_synced
    _n_points
  ))

  @doc """
  Whether a parameter is technical / developer-oriented (hidden in standard
  Scientist mode and revealed in Advanced mode via `html[data-dev]`).
  """
  def advanced_parameter?(%{visibility: vis, name: name}) do
    advanced_visibility?(vis) or MapSet.member?(@advanced_param_names, name)
  end

  def advanced_parameter?(_), do: false

  @doc "Whether a command is marked for advanced/expert visibility."
  def advanced_command?(%{visibility: vis}), do: advanced_visibility?(vis)
  def advanced_command?(_), do: false

  defp advanced_visibility?(vis) when is_binary(vis),
    do: String.downcase(String.trim(vis)) in @advanced_visibilities

  defp advanced_visibility?(_), do: false
end
