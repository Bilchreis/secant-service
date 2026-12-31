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
  use Phoenix.Component

  alias SecantService.Acquisition
  alias SecantService.SecNodes.Module
  alias SecantService.Util
  alias SecantService.Visibility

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

  @doc """
  The module cards of the dashboard by group, in the order of `group_modules/1`:
  `[{label, controllers, others}]`, acquisition controllers apart from the other
  modules. The channels of an acquisition are left out, as they show inside
  their controller's card.
  """
  def group_cards(modules) do
    claimed = Acquisition.channel_names(modules)

    modules
    |> Enum.reject(&MapSet.member?(claimed, &1.name))
    |> group_modules()
    |> Enum.map(fn {label, mods} ->
      {controllers, others} = Enum.split_with(mods, &Acquisition.controller?/1)
      {label, controllers, others}
    end)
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

  @doc "What a module of an interface class is for, in a word."
  def class_word(class) do
    case class && String.downcase(class) do
      "readable" -> "Sensor"
      "writable" -> "Setting"
      class when class in ["drivable", "calibratable"] -> "Controlled"
      "communicator" -> "Connection"
      "acquisition" <> _ -> "Measurement"
      _ -> "Module"
    end
  end

  @doc "What a module is, on its card: the first line of its description, or its class in a word."
  def module_subtitle(module) do
    case module.description && String.trim(module.description) do
      text when text in [nil, ""] -> class_word(module.highest_interface_class)
      text -> text |> String.split("\n", parts: 2) |> hd() |> String.trim()
    end
  end

  @doc """
  Whether a module is only shown with the advanced details: its author meant it
  for more than the ordinary user. Not when it has something to say (a warning
  or an error), and not while it is on screen.
  """
  def folded?(module, status, selected?),
    do: Visibility.advanced?(module) and status not in [:warning, :error] and not selected?

  @doc """
  The `target` that the plot of a card shows beside the value, nil without one.
  The plot is for everyone, so a target that is not is left out.
  """
  def plotted_target(module) do
    target = Module.get_parameter(module, "target")
    if target && not Visibility.advanced?(target), do: target
  end

  @doc "A status code in words: `NOT_READY` is \"Not ready\"."
  def status_word(code) when code in [nil, ""], do: code

  def status_word(code),
    do: code |> to_string() |> String.replace("_", " ") |> String.capitalize()

  def node_id_str(node), do: "#{node.host}:#{node.port}"

  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :what, :string, required: true, doc: "in the singular"

  @doc "Says how many things only show with the advanced details, and shows them."
  def folded_note(assigns) do
    ~H"""
    <button
      :if={@count > 0}
      id={@id}
      type="button"
      phx-hook="ViewChoice"
      data-choice="advanced"
      data-value="on"
      class="sc-plain cursor-pointer rounded px-1.5 py-1 text-left text-xs text-muted hover:bg-base-200 hover:text-base-content"
    >
      {@count} advanced {@what}{if @count > 1, do: "s"} hidden · <span class="underline">show</span>
    </button>
    """
  end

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

  # what a node sends can be of any length
  @error_length 300

  @doc """
  What a node answered instead of its description, as `"class: text"`; nil if it
  said nothing or answers as it should.
  """
  def handshake_error_text(%{state: :could_not_initialize, handshake_error: %{} = error}) do
    [error[:class], error[:text]]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.map_join(": ", &if(is_binary(&1), do: &1, else: inspect(&1)))
    |> String.slice(0, @error_length)
    |> String.trim_trailing(".")
    |> then(&if(&1 != "", do: &1))
  end

  def handshake_error_text(_node), do: nil
end
