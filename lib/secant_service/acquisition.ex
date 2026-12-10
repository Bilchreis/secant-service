defmodule SecantService.Acquisition do
  @moduledoc """
  Ties an `AcquisitionController` to its `AcquisitionChannel` modules.

  The controller's `acquisition_channels` property maps a role (the key, e.g.
  `"t"` for the time channel) to a channel module name. The property ends up
  in the module's custom properties, with string keys when loaded from the
  database and atom keys straight from a description.
  """

  @doc "True for a module whose interface classes include AcquisitionController."
  def controller?(%{interface_classes: classes}) when is_list(classes),
    do: "AcquisitionController" in classes

  def controller?(_), do: false

  @doc """
  The channels of `controller` as `[{role, channel_name, module_or_nil}]`, the
  `t` role first and the rest by role. `module_or_nil` is the channel module
  from `modules`, or nil if the node has no module of that name.
  """
  def channels(controller, modules) do
    by_name = Map.new(modules, &{&1.name, &1})

    controller
    |> channel_map()
    |> Enum.map(fn {role, name} -> {role, name, Map.get(by_name, name)} end)
    |> Enum.sort_by(fn {role, _, _} -> {role != "t", role} end)
  end

  @doc "Names of all modules that some controller in `modules` claims as a channel."
  def channel_names(modules) do
    names = MapSet.new(modules, & &1.name)

    for module <- modules,
        controller?(module),
        {_role, name} <- channel_map(module),
        MapSet.member?(names, name),
        into: MapSet.new(),
        do: name
  end

  @doc """
  The controller of `module` among `modules` and the role it has there, as
  `{controller, role}`, or nil when no controller claims it.
  """
  def controller_of(%{name: name}, modules) do
    Enum.find_value(modules, fn module ->
      if controller?(module) do
        Enum.find_value(channel_map(module), fn
          {role, ^name} -> {module, role}
          _ -> nil
        end)
      end
    end)
  end

  @doc """
  The channels of `controller` whose full data can be recorded, as maps
  with the keys `role`, `channel` (module name), `command`, `kind`,
  `result` (the command's result datainfo) and `unit`, the `t` role first.

  A channel qualifies when it is an AcquisitionChannel and has a `get_data`
  command without argument that returns a `matrix` (`kind: :matrix`) or an
  array of `double` or `int` members (`kind: {:array, :f8 | :i8}`). frappy
  nodes that don't know `get_data` yet export it as `_get_data`, which
  counts too; `get_data` wins when a channel has both. `command` is the name
  found, the one to send.

  `unit` is the array members' unit. A matrix has none in its datainfo, so
  its unit is the one of the channel's `value`, a reduction of the same
  quantity: a best guess.

  `since` is the datainfo of the `data` member of `_get_data_since` (a
  `matrix`) when the channel can be fetched while its acquisition runs: its
  interface classes include `_BufferedAcquisitionChannel` and it has a
  `_get_data_since` command with an `int` argument returning a struct whose
  `data` member is a `matrix`. Otherwise nil.

  `modules` must have their `commands` loaded (and `parameters`, for the unit
  of a matrix).
  """
  def recordable_channels(controller, modules) do
    for {role, name, %{} = module} <- channels(controller, modules),
        "AcquisitionChannel" in List.wrap(module.interface_classes),
        recordable = recordable(module),
        do: Map.merge(recordable, %{role: role, channel: name})
  end

  @doc "The controllers in `modules` with at least one recordable channel, as `{controller, channels}`."
  def recordable_controllers(modules) do
    for module <- modules,
        controller?(module),
        channels = recordable_channels(module, modules),
        channels != [],
        do: {module, channels}
  end

  defp recordable(module) do
    commands = loaded(module, :commands)

    with %{} = command <-
           Enum.find(commands, &(&1.name == "get_data")) ||
             Enum.find(commands, &(&1.name == "_get_data")),
         true <- command.argument in [nil, %{}],
         {:ok, kind, unit} <- result_kind(command.result, module) do
      %{
        command: command.name,
        kind: kind,
        result: command.result,
        unit: unit,
        since: since(module)
      }
    else
      _ -> nil
    end
  end

  @doc """
  Whether every channel of a controller (from `recordable_channels/2`) can be
  fetched while its acquisition runs. A controller with one channel that
  can't is fetched only at the end of each cycle.
  """
  def incremental?([_ | _] = channels), do: Enum.all?(channels, &(&1[:since] != nil))
  def incremental?(_channels), do: false

  defp since(module) do
    with true <- "_BufferedAcquisitionChannel" in List.wrap(module.interface_classes),
         %{} = command <- Enum.find(loaded(module, :commands), &(&1.name == "_get_data_since")),
         %{"type" => "int"} <- command.argument,
         %{"type" => "struct", "members" => %{"data" => %{"type" => "matrix"} = data}} <-
           command.result do
      data
    else
      _ -> nil
    end
  end

  defp result_kind(%{"type" => "matrix"}, module), do: {:ok, :matrix, value_unit(module)}

  defp result_kind(%{"type" => "array", "members" => %{"type" => "double"} = members}, _),
    do: {:ok, {:array, :f8}, members["unit"]}

  defp result_kind(%{"type" => "array", "members" => %{"type" => "int"} = members}, _),
    do: {:ok, {:array, :i8}, members["unit"]}

  defp result_kind(_result, _module), do: :error

  defp value_unit(module) do
    case Enum.find(loaded(module, :parameters), &(&1.name == "value")) do
      %{datainfo: %{"unit" => unit}} when is_binary(unit) -> unit
      _ -> nil
    end
  end

  defp loaded(module, key) do
    case Map.get(module, key) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp channel_map(%{custom_properties: props}) when is_map(props) do
    case Map.get(props, "acquisition_channels") || Map.get(props, :acquisition_channels) do
      channels when is_map(channels) ->
        for {role, name} <- channels,
            is_binary(name) or is_atom(name),
            do: {to_string(role), to_string(name)}

      _ ->
        []
    end
  end

  defp channel_map(_), do: []

  @doc """
  How far a channel is towards its `goal`, as a float in 0..1, or nil when
  there is nothing to show: the goal is disabled, a value is missing, or
  either one is not a plain number. A goal of 0 or less has no progress.
  """
  def goal_progress(value, goal, goal_enable \\ true)

  def goal_progress(value, goal, goal_enable)
      when is_number(value) and is_number(goal) and goal > 0 and goal_enable != false,
      do: value |> Kernel./(goal) |> max(0.0) |> min(1.0)

  def goal_progress(_, _, _), do: nil
end
