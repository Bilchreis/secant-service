defmodule SecantService.PlotDB.Calibration do
  @moduledoc """
  Builds the 4-panel ECharts option for a `Calibratable` SECoP module
  (forward, inverse, roundtrip, and roundtrip error curves), reading live
  coefficients from `SecantClient.NodeTable`.
  """

  alias SecantClient.NodeTable
  alias SecantService.PlotDB
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Module

  @doc "Builds the calibration plot map for `module`, or `PlotDB.not_plottable/0`."
  def build(%Module{} = module) do
    %{sec_node: %{node_id: node_id}} = SecNodes.get_module!(module.id)

    with {:ok, module_atom} <- existing_atom(module.name),
         fwd when is_list(fwd) <-
           lookup_calib_coeff(node_id, module_atom, [
             "_forward_calib_coeff",
             "_forward_calibration_coefficients"
           ]),
         inv when is_list(inv) <-
           lookup_calib_coeff(node_id, module_atom, [
             "_inverse_calib_coeff",
             "_inverse_calibration_coefficients"
           ]) do
      build_option(node_id, module_atom, module, fwd, inv)
    else
      _ -> PlotDB.not_plottable()
    end
  end

  defp build_option(node_id, module_atom, module, fwd, inv) do
    value_param = Enum.find(module.parameters, &(&1.name == "value"))
    {x_min, x_max} = calib_range(node_id, module_atom, module)

    n = 100
    step = (x_max - x_min) / (n - 1)
    setpoints = Enum.map(0..(n - 1), &(x_min + step * &1))

    hw_values = Enum.map(setpoints, &polyval(fwd, &1))
    calib_readback = Enum.map(hw_values, &polyval(inv, &1))
    roundtrip_err = Enum.zip_with(calib_readback, setpoints, &(&1 - &2))

    unit = (value_param && get_in(value_param.datainfo || %{}, ["unit"])) || ""
    unit_label = if unit != "", do: " (#{unit})", else: ""

    identity_line = Enum.zip_with(setpoints, setpoints, &[&1, &2])

    series = [
      curve("hardware value", 0, Enum.zip_with(setpoints, hw_values, &[&1, &2]), "steelblue"),
      identity("identity_fwd", 0, identity_line),
      curve(
        "calibrated readback",
        1,
        Enum.zip_with(hw_values, calib_readback, &[&1, &2]),
        "crimson"
      ),
      identity("identity_inv", 1, Enum.zip_with(hw_values, hw_values, &[&1, &2])),
      curve(
        "roundtrip result",
        2,
        Enum.zip_with(setpoints, calib_readback, &[&1, &2]),
        "seagreen"
      ),
      identity("identity_rt", 2, identity_line),
      curve(
        "roundtrip error",
        3,
        Enum.zip_with(setpoints, roundtrip_err, &[&1, &2]),
        "mediumpurple"
      )
    ]

    option = %{
      backgroundColor: "transparent",
      grid: [
        %{left: "5%", top: "8%", width: "42%", height: "38%", containLabel: true},
        %{left: "55%", top: "8%", width: "42%", height: "38%", containLabel: true},
        %{left: "5%", top: "58%", width: "42%", height: "34%", containLabel: true},
        %{left: "55%", top: "58%", width: "42%", height: "34%", containLabel: true}
      ],
      xAxis: [
        x_axis(0, "Setpoint#{unit_label}"),
        x_axis(1, "Raw hardware value#{unit_label}"),
        x_axis(2, "Setpoint#{unit_label}"),
        x_axis(3, "Setpoint#{unit_label}")
      ],
      yAxis: [
        y_axis(0, "Hardware value#{unit_label}"),
        y_axis(1, "Calibrated readback#{unit_label}"),
        y_axis(2, "Calibrated readback#{unit_label}"),
        y_axis(3, "Error#{unit_label}")
      ],
      title: [
        panel_title("Forward Calibration: Setpoint → Hardware", "26%", "1%"),
        panel_title("Inverse Calibration: Hardware → Readback", "76%", "1%"),
        panel_title("Roundtrip: Setpoint → Forward → Inverse", "26%", "51%"),
        panel_title("Roundtrip Error", "76%", "51%")
      ],
      legend: %{show: false},
      series: series
    }

    %{
      plottable: true,
      plot_available: true,
      option: option,
      fwd_coeffs: fwd,
      inv_coeffs: inv
    }
  end

  defp curve(name, idx, data, color) do
    %{
      name: name,
      type: "line",
      symbol: "none",
      xAxisIndex: idx,
      yAxisIndex: idx,
      data: data,
      lineStyle: %{color: color}
    }
  end

  defp identity(name, idx, data) do
    %{
      name: name,
      type: "line",
      symbol: "none",
      xAxisIndex: idx,
      yAxisIndex: idx,
      data: data,
      lineStyle: %{color: "gray", type: "dashed", opacity: 0.5},
      silent: true
    }
  end

  defp x_axis(idx, name),
    do: %{gridIndex: idx, type: "value", name: name, nameLocation: "middle", nameGap: 25}

  defp y_axis(idx, name) do
    %{
      gridIndex: idx,
      type: "value",
      name: name,
      nameLocation: "middle",
      nameRotate: 90,
      nameGap: 50
    }
  end

  defp panel_title(text, left, top),
    do: %{text: text, left: left, top: top, textAlign: "center", textStyle: %{fontSize: 12}}

  defp lookup_calib_coeff(node_id, module_atom, names) do
    Enum.find_value(names, &lookup_param_value(node_id, module_atom, &1))
  end

  defp lookup_param_value(node_id, module_atom, name) do
    with {:ok, param_atom} <- existing_atom(name),
         {:ok, %{data_report: [value, _]}} <-
           NodeTable.lookup({:service, node_id}, {:data_report, module_atom, param_atom}) do
      value
    else
      _ -> nil
    end
  end

  defp existing_atom(name) do
    {:ok, String.to_existing_atom(name)}
  rescue
    ArgumentError -> :error
  end

  defp polyval(coeffs, x) do
    coeffs
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {c, i}, acc -> acc + c * :math.pow(x, i) end)
  end

  defp calib_range(node_id, module_atom, module) do
    case lookup_param_value(node_id, module_atom, "target_limits") do
      [min, max] when is_number(min) and is_number(max) and min < max ->
        {min * 1.0, max * 1.0}

      _ ->
        resolve_fallback_range(node_id, module_atom, module)
    end
  end

  defp resolve_fallback_range(node_id, module_atom, module) do
    target_di = param_datainfo(module, "target")
    t_min = lookup_param_value(node_id, module_atom, "target_min")
    t_max = lookup_param_value(node_id, module_atom, "target_max")

    resolved_min = first_float([t_min, target_di["min"]])
    resolved_max = first_float([t_max, target_di["max"]])

    if valid_range?(resolved_min, resolved_max) do
      {resolved_min, resolved_max}
    else
      value_di = param_datainfo(module, "value")
      v_min = first_float([value_di["min"]])
      v_max = first_float([value_di["max"]])
      if valid_range?(v_min, v_max), do: {v_min, v_max}, else: {-50.0, 50.0}
    end
  end

  defp param_datainfo(module, name) do
    case Enum.find(module.parameters, &(&1.name == name)) do
      %{datainfo: %{} = di} -> di
      _ -> %{}
    end
  end

  defp first_float(values) do
    case Enum.find(values, &is_number/1) do
      nil -> nil
      n -> n * 1.0
    end
  end

  defp valid_range?(lo, hi), do: is_number(lo) and is_number(hi) and lo < hi
end
