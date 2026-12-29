defmodule SecantService.DescribeMessageTransformer do
  alias SecantService.Python
  alias SecantService.Util
  require Logger

  @moduledoc """
  Transforms SecantClient.NodeStatem state into database-ready format for Ash resources.
  Pure transformation logic with no database interaction.
  """

  @doc """
  Transforms a SecantClient.NodeStatem state into the format expected by SecNode Ash resource.

  ## Parameters
  - `statem_state` - The state map from SecantClient.NodeStatem containing:
    - `:host` - Host address
    - `:port` - Port number
    - `:equipment_id` - Equipment identifier
    - `:description` - Parsed description map
    - `:raw_description` - Raw JSON description string
    - `:uuid` - Optional UUID (will be generated if not provided)
    - Other metadata fields

  ## Returns
  Map ready for Ash.Changeset.for_create/2
  """
  def transform(statem_state) do
    description = statem_state[:description] || %{}
    properties = description[:properties] || %{}

    describe_str = Jason.encode!(statem_state[:raw_description])

    # takes a while in Python, so most tests go without
    ophyd_class =
      with true <- Application.get_env(:secant_service, :generate_ophyd_class, true),
           {:ok, class_str} <- ophyd_class(describe_str) do
        class_str
      else
        _ -> nil
      end

    ret = %{
      uuid: statem_state[:uuid] || Ash.UUID.generate(),
      equipment_id: statem_state[:equipment_id] || properties[:equipment_id],
      host: to_string(statem_state[:host]),
      port: statem_state[:port],
      description: properties[:description],
      secop_version: idn_version(statem_state[:idn]),
      firmware: properties[:firmware],
      implementor: properties[:implementor],
      timeout: properties[:timeout],
      describe_message: statem_state[:raw_description],
      describe_message_raw: describe_str,
      ophyd_class: ophyd_class,
      custom_properties: extract_custom_properties(properties),
      modules: transform_modules(description[:modules] || %{})
    }

    ret
  end

  defp idn_version(%{version: version}) when is_binary(version) do
    case String.trim(version) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp idn_version(_idn), do: nil

  defp transform_modules(modules_map) when is_map(modules_map) do
    Enum.map(modules_map, fn {module_name, module_data} ->
      parameters = module_data[:parameters] || %{}
      commands = module_data[:commands] || %{}
      properties = module_data[:properties] || %{}

      %{
        name: to_string(module_name),
        description: properties[:description],
        interface_classes: properties[:interface_classes] || [],
        highest_interface_class: Util.get_highest_if_class(properties[:interface_classes] || []),
        visibility: properties[:visibility] |> to_string(),
        group: properties[:group],
        meaning: properties[:meaning],
        implementation: properties[:implementation],
        custom_properties: extract_module_custom_properties(properties),
        parameters: transform_parameters(parameters),
        commands: transform_commands(commands)
      }
    end)
  end

  defp transform_parameters(parameters) when is_map(parameters) do
    parameters
    |> Enum.map(fn {param_name, param_data} ->
      %{
        name: to_string(param_name),
        datainfo: param_data[:datainfo],
        readonly: param_data[:readonly],
        description: param_data[:description],
        group: param_data[:group],
        visibility: param_data[:visibility] |> to_string(),
        meaning: param_data[:meaning],
        checkable: param_data[:checkable],
        custom_properties: extract_accessible_custom_properties(param_data)
      }
    end)
  end

  defp transform_commands(commands) when is_map(commands) do
    commands
    |> Enum.map(fn {cmd_name, cmd_data} ->
      datainfo = cmd_data[:datainfo] || %{}

      %{
        name: to_string(cmd_name),
        description: cmd_data[:description],
        datainfo: datainfo,
        argument: datainfo[:argument],
        result: datainfo[:result],
        group: cmd_data[:group],
        visibility: cmd_data[:visibility] |> to_string(),
        meaning: cmd_data[:meaning],
        checkable: cmd_data[:checkable],
        custom_properties: extract_accessible_custom_properties(cmd_data)
      }
    end)
  end

  # Extract custom properties (fields not part of standard SECoP spec)
  defp extract_custom_properties(properties) when is_map(properties) do
    standard_keys = [:description, :equipment_id, :firmware, :implementor, :timeout]

    properties
    |> Map.drop(standard_keys)
  end

  defp extract_module_custom_properties(properties) when is_map(properties) do
    standard_keys = [
      :commands,
      :parameters,
      :description,
      :features,
      :group,
      :implementation,
      :interface_classes,
      :visibility,
      :meaning
    ]

    properties
    |> Map.drop(standard_keys)
  end

  defp extract_accessible_custom_properties(accessible_data) when is_map(accessible_data) do
    standard_keys = [
      :datainfo,
      :description,
      :readonly,
      :group,
      :visibility,
      :meaning,
      :checkable
    ]

    accessible_data
    |> Map.drop(standard_keys)
  end

  defp ophyd_class(describe_str) do
    {result, _globals} =
      Python.eval_quietly(
        """
        import json
        from secop_ophyd.GenNodeCode import GenNodeCode

        descr_str = descr.decode('utf-8') if isinstance(descr, bytes) else descr
        descr_dict = json.loads(descr_str)

        GenCode = GenNodeCode()

        GenCode.from_json_describe(json_data=descr_dict)

        GenCode.generate_code()

        """,
        %{"descr" => describe_str}
      )

    class_str = Pythonx.decode(result)

    {:ok, class_str}
  rescue
    e in Pythonx.Error ->
      Logger.error("Python runtime error in ophyd_class gen: #{inspect(e)}")
      {:error, "could not generate ophyd-async class"}
  end
end
