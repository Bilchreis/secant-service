defmodule SecantService.Acquisition do
  @moduledoc """
  Ties an `AcquisitionController` to its `AcquisitionChannel` modules, by the
  controller's `acquisition_channels` property: a map of role (e.g. `"t"`,
  the time channel) to channel module name.
  """

  def controller?(%{interface_classes: classes}) when is_list(classes),
    do: "AcquisitionController" in classes

  def controller?(_), do: false

  @doc """
  The channels of `controller` as `[{role, channel_name, module_or_nil}]`, the
  `t` role first; nil if the node has no module of that name.
  """
  def channels(controller, modules) do
    by_name = Map.new(modules, &{&1.name, &1})

    controller
    |> channel_map()
    |> Enum.map(fn {role, name} -> {role, name, Map.get(by_name, name)} end)
    |> Enum.sort_by(fn {role, _, _} -> {role != "t", role} end)
  end

  @doc "Names of the modules that some controller in `modules` claims as a channel."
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
  The first controller among `modules` that claims `module`, with the role it
  has there: `{controller, role}`, or nil.
  """
  def controller_of(%{} = module, modules) do
    case controllers_of(module, modules) do
      [first | _] -> first
      [] -> nil
    end
  end

  @doc "Every controller among `modules` that claims `module`, as `[{controller, role}]`."
  def controllers_of(%{name: name}, modules) do
    for module <- modules,
        controller?(module),
        role <- [Enum.find_value(channel_map(module), fn {role, n} -> n == name && role end)],
        role,
        do: {module, role}
  end

  @doc """
  What `SecantService.PlotDB.Activity` needs to mark when the controller of
  `module` acquires: `%{sec_node_id, controller, status_parameter, cycles?}`.
  `cycles?` says whether the recorder keeps cycles of the controller. nil
  unless exactly one controller claims `module`, is not `module` itself and has
  a `status` parameter (`parameters` loaded).
  """
  def activity_source(%{name: name} = module, modules) when is_list(modules) do
    with [{%{name: controller_name} = controller, _role}] when controller_name != name <-
           controllers_of(module, modules),
         %{} = status <- Enum.find(loaded(controller, :parameters), &(&1.name == "status")) do
      %{
        sec_node_id: Map.get(module, :sec_node_id) || Map.get(controller, :sec_node_id),
        controller: controller_name,
        status_parameter: status,
        cycles?: recordable_channels(controller, modules) != []
      }
    else
      _ -> nil
    end
  end

  def activity_source(_module, _modules), do: nil

  @doc "`activity_source/2` of every module in `modules` that has one, by module name."
  def activity_sources(modules) when is_list(modules) do
    for module <- modules,
        source = activity_source(module, modules),
        into: %{},
        do: {module.name, source}
  end

  def activity_sources(_modules), do: %{}

  @doc """
  The channels of `controller` whose full data can be recorded, the `t` role
  first. `modules` need their `commands` loaded, and `parameters` for units.

  A channel qualifies with a `get_data` command without argument that returns
  a `matrix` or an array of `double` or `int`. `_get_data` counts too: frappy
  exports it under that name when it doesn't know `get_data`. Each is a map of

    * `role` and `channel` (the module name);
    * `command`: the name to send;
    * `kind`: `:matrix` or `{:array, :f8 | :i8}`;
    * `result`: the command's result datainfo;
    * `unit`: that of the array's members. A matrix has none, so it is the
      unit of the channel's `value`, a best guess;
    * `since`: the matrix datainfo of `_get_data_since`'s `data`, if the
      channel can be fetched while its acquisition runs, else nil. It can if
      it has the interface class `_BufferedAcquisitionChannel` and that
      command takes an `int`.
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
  Whether all of a controller's `channels` (from `recordable_channels/2`) can
  be fetched while an acquisition runs. Otherwise it is fetched at the end.
  """
  def incremental?([_ | _] = channels), do: Enum.all?(channels, &(&1[:since] != nil))
  def incremental?(_channels), do: false

  @doc """
  Where the acquisition plot of channel `module` gets its data: `%{sec_node_id, controller,
  role, mode, unit}`, or nil unless it is a one-dimensional recordable channel whose
  controller also has such a `"t"` channel.

  `mode` is `:incremental` when all the controller's recordable channels support
  `_get_data_since`, otherwise `:end_of_cycle`. Of several controllers that claim a channel,
  the first in `modules` whose data can be plotted wins.
  """
  def channel_source(%{name: name}, modules), do: sources_by_module(modules)[name]
  def channel_source(_module, _modules), do: nil

  @doc "The `channel_source/2` of every channel in `modules` that has one, by module name."
  def sources_by_module(modules) when is_list(modules) do
    for {controller, channels} <- recordable_controllers(modules),
        has_1d_time_channel?(channels),
        mode = if(incremental?(channels), do: :incremental, else: :end_of_cycle),
        ch <- channels,
        one_dimensional?(ch),
        reduce: %{} do
      sources ->
        mod = Enum.find(modules, &(&1.name == ch.channel))

        Map.put_new(sources, ch.channel, %{
          sec_node_id: Map.get(mod, :sec_node_id) || Map.get(controller, :sec_node_id),
          controller: controller.name,
          role: ch.role,
          mode: mode,
          unit: ch.unit
        })
    end
  end

  def sources_by_module(_modules), do: %{}

  @doc "The x–y source of two `channel_source/2` results, or nil when they don't share a controller."
  def xy_source_from_channels(
        %{sec_node_id: node_id, controller: controller, role: x_role, mode: mode},
        %{sec_node_id: node_id, controller: controller, role: y_role}
      ) do
    %{
      sec_node_id: node_id,
      controller: controller,
      x_role: x_role,
      y_role: y_role,
      mode: mode
    }
  end

  def xy_source_from_channels(_x, _y), do: nil

  defp has_1d_time_channel?(channels) do
    case Enum.find(channels, &(&1.role == "t")) do
      nil -> false
      t -> one_dimensional?(t)
    end
  end

  defp one_dimensional?(%{kind: {:array, _}}), do: true
  defp one_dimensional?(%{kind: :matrix, result: %{"maxlen" => [_]}}), do: true
  defp one_dimensional?(_), do: false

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
  How far a channel is towards its `goal`, in 0..1, or nil when there is
  nothing to show: the goal is disabled, not above 0, or a value is missing.
  """
  def goal_progress(value, goal, goal_enable \\ true)

  def goal_progress(value, goal, goal_enable)
      when is_number(value) and is_number(goal) and goal > 0 and goal_enable != false,
      do: value |> Kernel./(goal) |> max(0.0) |> min(1.0)

  def goal_progress(_, _, _), do: nil
end
