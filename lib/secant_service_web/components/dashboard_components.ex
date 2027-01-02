defmodule SecantServiceWeb.DashboardComponents do
  @moduledoc """
  Shared helpers of the node views: module grouping, ids, connection state.

  The node views are rendered from the node's self-description, so they may not
  assume a module or parameter beyond what SECoP defines (`value`, `target`,
  `status`, `stop`, `go`). Only a module bound to a role of a system with a
  definition in code (`SecantServiceWeb.Systems`) guarantees more.
  """
  use Phoenix.Component

  alias SecantService.Acquisition
  alias SecantService.SecNodes.Module
  alias SecantService.Systems
  alias SecantService.Util
  alias SecantService.Visibility

  @doc "Modules by their SECoP `group` as `[{label, modules}]`, ungrouped ones last."
  def group_modules(modules) do
    {ungrouped, grouped} =
      modules
      |> Enum.sort_by(&Systems.natural_key(&1.name))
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
  The module cards by group, in the order of `group_modules/1`: `[{label,
  controllers, others}]`, acquisition controllers apart. The channels of an
  acquisition are left out, as they show inside their controller's card.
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

  @doc "The first line of a module's description, or its class in a word."
  def module_subtitle(module) do
    case module.description && String.trim(module.description) do
      text when text in [nil, ""] -> class_word(module.highest_interface_class)
      text -> text |> String.split("\n", parts: 2) |> hd() |> String.trim()
    end
  end

  @doc """
  Whether a module is only shown with the advanced details. Never while it has a
  warning or an error, or is on screen.
  """
  def folded?(module, status, selected?),
    do: Visibility.advanced?(module) and status not in [:warning, :error] and not selected?

  @doc """
  The `target` that a card's plot shows beside the value. nil without one, and for
  an advanced one, as the plot is for everyone.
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

  def recording_state_label(:active), do: "Live"
  def recording_state_label(state) when state in [:processed, :archived], do: "Finished"
  def recording_state_label(:trashed), do: "In trash"

  @doc "DOM and component id of a card's sparkline."
  # The uuid changes with the description: a new id makes LiveView start the
  # component from scratch instead of keeping state for the old description.
  def sparkline_id(node, module_name),
    do: "spark:#{node.uuid}:#{node.host}:#{node.port}:#{module_name}"

  @doc "`:initialized` (live), `:paused`, or the raw state of a node that is not connected."
  def conn_state(%{state: :initialized, active: false}), do: :paused
  def conn_state(%{state: state}), do: state
  def conn_state(_), do: :disconnected

  # a node can send text of any length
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
