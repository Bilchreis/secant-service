defmodule SecantService.PlotDB.CustomPlotTest do
  @moduledoc """
  Building a system role's custom module plot from stored readings: a lines
  plot of traces into parameters, struct fields and array elements, and an
  array plot with labelled indexes.
  """
  # inserts readings: hypertable chunk creation deadlocks with other tests
  # inserting readings concurrently
  use SecantService.DataCase, async: false

  alias SecantService.PlotDB
  alias SecantService.PlotDB.ArrayPlot
  alias SecantService.PlotDB.DTypes.ArrayLatest
  alias SecantService.PlotDB.LabelSource
  alias SecantService.PlotDB.LinesPlot
  alias SecantService.PlotDB.TimePlot
  alias SecantService.PlotDB.Trace
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage

  @start ~U[2026-11-27 08:00:00.000000Z]

  @double %{"type" => "double", "unit" => "A"}
  @mfc %{
    "type" => "struct",
    "members" => %{
      "composition" => %{
        "type" => "array",
        "maxlen" => 4,
        "members" => %{"type" => "double", "unit" => "%"}
      },
      "gas_list" => %{"type" => "array", "maxlen" => 4, "members" => %{"type" => "string"}},
      "total_flow" => %{"type" => "double", "unit" => "ml/min"}
    }
  }
  @spectrum %{"type" => "array", "maxlen" => 100, "members" => %{"type" => "double"}}

  @mfc_plot %LinesPlot{
    traces: [
      %Trace{
        param: "value",
        path: ["composition"],
        pick: :each,
        label: %LabelSource{path: ["gas_list"]}
      },
      %Trace{param: "value", path: ["total_flow"], axis: 1}
    ]
  }

  @mixture_plot %LinesPlot{
    panels: [%{name: "composition", unit: "%", min: 0, max: 100}, %{name: "total flow"}],
    traces: [
      %Trace{
        param: "value",
        path: ["composition"],
        pick: :each,
        label: %LabelSource{path: ["gas_list"]},
        stack: "gases"
      },
      %Trace{param: "value", path: ["total_flow"], label: "total flow", panel: 1},
      %Trace{
        param: "target",
        path: ["total_flow"],
        label: "target",
        setpoint?: true,
        stack: "ignored",
        panel: 1
      }
    ]
  }

  defp at(s), do: DateTime.add(@start, s, :second)
  defp ms(s), do: DateTime.to_unix(at(s), :millisecond)

  defp module_with(params) do
    node = generate(sec_node())
    module = generate(sec_module(sec_node_id: node.uuid, interface_classes: ["Readable"]))

    for {name, datainfo} <- params,
        do: generate(parameter(name: name, datainfo: datainfo, module_id: module.id))

    {node, Ash.load!(module, :parameters)}
  end

  defp param(module, name), do: Enum.find(module.parameters, &(&1.name == name))

  # readings one second apart from @start
  defp insert(param, values) do
    rows =
      for {value, i} <- Enum.with_index(values),
          do: Storage.to_row(value, param, at(i), %{})

    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)
  end

  defp mfc(composition, gases),
    do: %{"composition" => composition, "gas_list" => gases, "total_flow" => 2.0}

  defp series(plot), do: Enum.map(plot.option.series, & &1.name)

  # a historical plot pins its first reading to where it starts: compare values
  defp values(series), do: Enum.map(series.data, &List.last/1)

  defp count_queries(fun) do
    ref = make_ref()
    me = self()

    :telemetry.attach(
      {__MODULE__, ref},
      [:secant_service, :repo, :query],
      fn _event, _measurements, _meta, _ -> send(me, {ref, :query}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach({__MODULE__, ref})
    end

    count = fn count -> receive(do: ({^ref, :query} -> count.(count) + 1), after: (0 -> 0)) end
    count.(count)
  end

  describe "lines plot" do
    test "the MFC group: gas-labelled composition and total flow on a second axis" do
      {_node, module} = module_with([{"value", @mfc}])

      insert(param(module, "value"), [
        mfc([10.0, 20.0, 30.0, 40.0], ["N2", "H2", "CO", "O2"]),
        mfc([15.0, 15.0, 30.0, 40.0], ["N2", "H2", "CO", "O2"])
      ])

      plot = PlotDB.init(module, :historical, @mfc_plot)

      assert series(plot) == [
               "value.composition[0]",
               "value.composition[1]",
               "value.composition[2]",
               "value.composition[3]",
               "value.total_flow"
             ]

      assert Enum.map(plot.option.series, &Map.get(&1, :_label)) == ["N2", "H2", "CO", "O2", nil]

      [composition | _] = plot.option.series
      assert values(composition) == [10.0, 15.0]
      refute Map.has_key?(composition, :yAxisIndex)
      assert %{yAxisIndex: 1, data: [[_, 2.0], [_, 2.0]]} = List.last(plot.option.series)

      assert [%{name: "%"}, %{name: "ml/min", position: "right"}] = plot.option.yAxis
      assert Map.keys(plot.traces) == ["value"]
      assert [%{series: "value"}] = plot.resolved
    end

    test "panels: stacked gas fractions over the total flow and its target" do
      {_node, module} = module_with([{"value", @mfc}, {"target", @mfc}])

      insert(param(module, "value"), [
        mfc([10.0, 20.0, 30.0, 40.0], ["N2", "H2", "CO", "O2"]),
        %{"total_flow" => 3.0},
        mfc([15.0, 15.0, 30.0, 40.0], ["N2", "H2", "CO", "O2"])
      ])

      insert(param(module, "target"), [mfc([15.0, 15.0, 30.0, 40.0], ["N2", "H2", "CO", "O2"])])

      plot = PlotDB.init(module, :historical, @mixture_plot)

      assert series(plot) == [
               "value.composition[0]",
               "value.composition[1]",
               "value.composition[2]",
               "value.composition[3]",
               "value.total_flow",
               "target.total_flow"
             ]

      [n2 | _] = plot.option.series

      # every reading keeps its place in the stack, a missing fraction too
      assert values(n2) == [10.0, nil, 15.0]

      assert %{
               stack: "0:0:gases",
               _stacked: true,
               large: false,
               areaStyle: %{},
               xAxisIndex: 0
             } = n2

      refute Map.has_key?(n2, :sampling)

      assert [%{xAxisIndex: 1, yAxisIndex: 1}, %{xAxisIndex: 1, _held: true} = target] =
               Enum.drop(plot.option.series, 4)

      refute Map.has_key?(target, :stack)

      assert [
               %{name: "composition (%)", min: 0, max: 100, gridIndex: 0},
               %{name: "total flow (ml/min)", gridIndex: 1}
             ] = plot.option.yAxis

      assert [%{gridIndex: 0, axisLabel: %{show: false}}, %{gridIndex: 1} = lowest] =
               plot.option.xAxis

      refute Map.has_key?(lowest, :axisLabel)
      assert [%{top: 44}, %{}] = plot.option.grid
      assert plot.option._panels == 2
      assert %{dataZoom: [%{xAxisIndex: [0, 1]}]} = plot.option

      # no band on a stacked area
      assert [%{series: "value", stacked?: true}, %{series: "target", stacked?: false}] =
               Enum.sort_by(plot.resolved, & &1.series, :desc)

      refute Map.has_key?(plot.option, :_envelope)

      # laid out again for the chart's height
      tall = TimePlot.fit_height(plot, 600)
      assert [%{top: 44, height: h}, %{top: top}] = tall.option.grid
      assert top == 44 + h + 32
      assert TimePlot.min_height(plot) == 260
    end

    test "panels: live readings keep a stacked trace's points in line" do
      {_node, module} = module_with([{"value", @mfc}])
      plot = PlotDB.init(module, :live, @mixture_plot)

      assert %{xAxis: [%{min: min}, %{min: min}]} = plot.option
      refute Map.has_key?(plot.option, :dataZoom)

      %{seriesUpdates: updates} =
        PlotDB.trace_updates(plot, [{%{composition: [1.0, 2.0], total_flow: 9.0}, 1000}], "value")

      assert Enum.map(updates, & &1.data) == [
               [[1000, 1.0]],
               [[1000, 2.0]],
               [[1000, nil]],
               [[1000, nil]],
               [[1000, 9.0]]
             ]
    end

    test "panels share one time extent, staggered readings and all" do
      {_node, module} = module_with([{"value", @double}, {"pressure", @double}])
      # value from second 0 to 1, pressure from second 5 to 9
      insert(param(module, "value"), [1.0, 2.0])

      rows =
        for i <- 5..9,
            do: Storage.to_row(1.0 * i, param(module, "pressure"), at(i), %{})

      %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)

      spec = %LinesPlot{
        panels: [%{name: "value"}, %{name: "pressure"}],
        traces: [%Trace{param: "value"}, %Trace{param: "pressure", panel: 1}]
      }

      plot = PlotDB.init(module, :historical, spec)

      assert [%{min: min, max: max}, %{min: min, max: max}] = plot.option.xAxis
      # from the first panel's first reading to the second's last
      assert min < ms(5) and max == ms(9)

      # a live plot's axes keep their range
      live = PlotDB.init(module, :live, spec)
      assert [%{min: lmin}, %{min: lmin}] = live.option.xAxis
    end

    test "a stack over several parameters is drawn as plain lines" do
      pair = %{"type" => "array", "maxlen" => 2, "members" => %{"type" => "double"}}
      {_node, module} = module_with([{"a", @double}, {"b", @double}, {"c", pair}])
      insert(param(module, "a"), [1.0])
      insert(param(module, "b"), [2.0])
      insert(param(module, "c"), [[1.0, 2.0]])

      spec = %LinesPlot{
        traces: [
          %Trace{param: "a", stack: "s"},
          %Trace{param: "b", stack: "s"},
          %Trace{param: "c", pick: :each, stack: "s", axis: 1}
        ]
      }

      plot = PlotDB.init(module, :live, spec)
      [a, b, c0, c1] = plot.option.series

      # a and b read different parameters; c's elements sit on the other axis
      refute Map.has_key?(a, :stack) or Map.has_key?(b, :stack)
      assert %{stack: "0:1:s", yAxisIndex: 1} = c0
      assert %{stack: "0:1:s"} = c1
      assert [%{scale: true}, %{scale: false}] = plot.option.yAxis
      assert Enum.all?(plot.traces["a"], &(&1.stack == nil))
    end

    test "a stacked axis includes 0, and a panel's min still wins" do
      {_node, module} = module_with([{"value", @mfc}])
      insert(param(module, "value"), [mfc([40.0, 60.0, 0.0, 0.0], ["N2", "H2", "CO", "O2"])])

      stacked = %Trace{param: "value", path: ["composition"], pick: :each, stack: "gases"}

      one = PlotDB.init(module, :live, %LinesPlot{traces: [stacked]})
      assert %{scale: false} = one.option.yAxis
      refute Map.has_key?(one.option.yAxis, :min)

      set = PlotDB.init(module, :live, %LinesPlot{panels: [%{min: 20}], traces: [stacked]})
      assert [%{min: 20}] = set.option.yAxis

      # an unstacked panel scales to its readings
      flow = %Trace{param: "value", path: ["total_flow"], panel: 1}
      two = PlotDB.init(module, :live, %LinesPlot{panels: [%{}, %{}], traces: [stacked, flow]})
      assert [%{scale: false}, %{scale: true}] = two.option.yAxis
    end

    test "one declared panel; odd panels and traces beyond them don't raise" do
      {_node, module} = module_with([{"value", @mfc}])
      insert(param(module, "value"), [mfc([1.0, 2.0, 3.0, 4.0], ["N2", "H2", "CO", "O2"])])
      flow = %Trace{param: "value", path: ["total_flow"]}

      one = PlotDB.init(module, :live, %LinesPlot{panels: [:odd], traces: [flow]})
      assert [%{gridIndex: 0, name: "ml/min"}] = one.option.yAxis
      assert one.option._panels == 1

      beyond = %LinesPlot{
        panels: [%{}],
        traces: [flow, %{flow | path: ["composition"], pick: {:index, 0}, panel: 3}]
      }

      assert series(PlotDB.init(module, :live, beyond)) == ["value.total_flow"]

      # a trace on no declared panel only: the generic plot
      assert PlotDB.init(module, :live, %LinesPlot{panels: [%{}], traces: [%{flow | panel: 1}]}).option[
               :_panels
             ] == nil

      # panels that aren't a list: one panel
      not_list =
        PlotDB.init(module, :live, %LinesPlot{panels: :nope, traces: [%{flow | panel: 2}]})

      assert series(not_list) == ["value.total_flow"]
      refute Map.has_key?(not_list.option, :_panels)
    end

    test "a stacked number trace has no band; an unstacked one on another panel keeps its own" do
      {_node, module} = module_with([{"value", @double}, {"pressure", @double}])
      insert(param(module, "value"), [1.0, 2.0])
      insert(param(module, "pressure"), [3.0, 4.0])

      spec = %LinesPlot{
        panels: [%{}, %{}],
        traces: [%Trace{param: "value", stack: "s"}, %Trace{param: "pressure", panel: 1}]
      }

      plot = PlotDB.init(module, :historical, spec)

      assert plot.option._envelope.series == [1]
      assert %{xAxisIndex: 1, yAxisIndex: 1} = Enum.at(plot.option.series, 1)

      assert [%{stacked?: false, series: "pressure"}, %{stacked?: true, series: "value"}] =
               Enum.sort_by(plot.resolved, & &1.series)
    end

    test "the same number on two panels is a series on each, named apart" do
      {_node, module} = module_with([{"value", @mfc}])
      flow = %Trace{param: "value", path: ["total_flow"]}

      spec = %LinesPlot{
        panels: [%{}, %{}],
        traces: [flow, %{flow | panel: 1}, %{flow | label: "again"}]
      }

      plot = PlotDB.init(module, :live, spec)

      assert series(plot) == ["value.total_flow", "value.total_flow@1"]
      assert [%{xAxisIndex: 0}, %{xAxisIndex: 1, _label: "value.total_flow"}] = plot.option.series

      %{seriesUpdates: updates} =
        PlotDB.trace_updates(plot, [{%{total_flow: 5.0}, 1000}], "value")

      assert Enum.map(updates, & &1.seriesIndex) == [0, 1]
    end

    test "a target on a second panel keeps its target style" do
      {_node, module} = module_with([{"target", %{"type" => "double"}}])
      target = %Trace{param: "target"}

      plot =
        PlotDB.init(module, :live, %LinesPlot{
          panels: [%{}, %{}],
          traces: [target, %{target | panel: 1}]
        })

      assert [first, second] = plot.option.series
      assert second.name == "target@1"

      assert Map.drop(first, [:name, :id, :xAxisIndex, :yAxisIndex, :_label, :data]) ==
               Map.drop(second, [:name, :id, :xAxisIndex, :yAxisIndex, :_label, :data])
    end

    test "a panel without a trace to draw is left out" do
      {_node, module} = module_with([{"value", @mfc}])
      insert(param(module, "value"), [mfc([1.0, 2.0, 3.0, 4.0], ["N2", "H2", "CO", "O2"])])

      spec = %LinesPlot{
        panels: [%{name: "missing"}, %{name: "flow"}],
        traces: [
          %Trace{param: "nothing", panel: 0},
          %Trace{param: "value", path: ["total_flow"], panel: 1}
        ]
      }

      plot = PlotDB.init(module, :live, spec)

      assert [%{name: "flow (ml/min)", gridIndex: 0}] = plot.option.yAxis
      assert [%{xAxisIndex: 0, yAxisIndex: 0}] = plot.option.series
      assert plot.option._panels == 1
    end

    test "equal labels still give a series each, and a missing label falls back" do
      {_node, module} = module_with([{"value", @mfc}])
      insert(param(module, "value"), [mfc([1.0, 2.0, 3.0, 4.0], ["N2", "N2", "CO"])])

      plot = PlotDB.init(module, :historical, @mfc_plot)

      assert length(plot.option.series) == 5
      assert Enum.map(plot.option.series, &Map.get(&1, :_label)) == ["N2", "N2", "CO", nil, nil]
    end

    test "costs a window per parameter, not per trace" do
      {_node, module} = module_with([{"value", @mfc}])
      insert(param(module, "value"), [mfc([1.0, 2.0, 3.0, 4.0], ["N2", "H2", "CO", "O2"])])

      one = %LinesPlot{
        traces: [%Trace{param: "value", path: ["composition"], pick: {:index, 0}}]
      }

      four = %LinesPlot{
        traces: [%Trace{param: "value", path: ["composition"], pick: :each}]
      }

      one_count = count_queries(fn -> PlotDB.init(module, :historical, one) end)
      four_count = count_queries(fn -> PlotDB.init(module, :historical, four) end)

      assert four_count == one_count
    end

    test "picks the spectrum elements of given masses, labelled by mass" do
      {_node, module} = module_with([{"value", @spectrum}, {"_mass", @spectrum}])
      insert(param(module, "_mass"), [[1.0, 2.0, 28.0, 44.0]])
      insert(param(module, "value"), [[0.1, 0.2, 0.3, 0.4], [0.5, 0.6, 0.7, 0.8]])
      mass = %LabelSource{param: "_mass", template: "m/z {}"}

      spec = %LinesPlot{
        traces:
          for(m <- [28, 44], do: %Trace{param: "value", pick: {:match, mass, m}, label: mass})
      }

      plot = PlotDB.init(module, :historical, spec)

      assert series(plot) == ["value[2]", "value[3]"]
      assert Enum.map(plot.option.series, & &1._label) == ["m/z 28", "m/z 44"]
      assert values(hd(plot.option.series)) == [0.3, 0.7]
    end

    test "a reading with no number at a trace's path gives no point" do
      {_node, module} = module_with([{"value", @mfc}])

      insert(param(module, "value"), [
        mfc([1.0, 2.0, 3.0, 4.0], []),
        %{"total_flow" => 3.0},
        mfc([5.0, 6.0, 7.0], [])
      ])

      plot = PlotDB.init(module, :historical, @mfc_plot)
      by_name = Map.new(plot.option.series, &{&1.name, values(&1)})

      assert by_name["value.composition[0]"] == [1.0, 5.0]
      assert by_name["value.composition[3]"] == [4.0]
      assert by_name["value.total_flow"] == [2.0, 3.0, 2.0]
    end

    test "setpoints are held, hidden traces start deselected" do
      {_node, module} = module_with([{"value", @double}, {"target", @double}, {"limit", @double}])
      insert(param(module, "value"), [1.0, 2.0])

      spec = %LinesPlot{
        traces: [
          %Trace{param: "value"},
          %Trace{param: "target", setpoint?: true},
          %Trace{param: "limit", hidden?: true}
        ]
      }

      plot = PlotDB.init(module, :live, spec)

      assert %{_held: true, _target: true} = Enum.at(plot.option.series, 1)
      assert plot.option.legend.selected == %{"limit" => false}
      assert [%{setpoint?: false}, %{series: "target", setpoint?: true}, _] = plot.resolved
    end

    test "live readings fan out to their traces by stable name" do
      {_node, module} = module_with([{"value", @mfc}])
      plot = PlotDB.init(module, :live, @mfc_plot)

      # live struct readings have atom keys; another gas list keeps the labels
      update =
        PlotDB.trace_updates(
          plot,
          [{%{composition: [1.0, 2.0, 3.0, 4.0], gas_list: ["Ar"], total_flow: 9.0}, 1000}],
          "value"
        )

      assert %{seriesUpdates: updates} = update
      assert Enum.map(updates, & &1.seriesIndex) == [0, 1, 2, 3, 4]
      assert List.last(updates).data == [[1000, 9.0]]
      assert PlotDB.trace_updates(plot, [{1.0, 1000}], "other") == %{seriesUpdates: []}
      assert PlotDB.drawn_params(plot, module) == ["value"]
    end

    test "a whole number parameter gets a band, an element trace doesn't" do
      {_node, module} = module_with([{"value", @spectrum}, {"pressure", @double}])
      insert(param(module, "pressure"), [1.0, 2.0])
      insert(param(module, "value"), [[1.0, 2.0]])

      spec = %LinesPlot{
        traces: [%Trace{param: "pressure"}, %Trace{param: "value", pick: {:index, 0}}]
      }

      plot = PlotDB.init(module, :historical, spec)
      assert plot.option._envelope.series == [0]
    end

    test "recording gaps; a session without spans estimates them for the whole value only" do
      {node, module} =
        module_with([{"value", @double}, {"spectrum", @spectrum}, {"pollinterval", @double}])

      insert(param(module, "value"), [1.0, 2.0])
      insert(param(module, "pollinterval"), [2.0])

      spec = %LinesPlot{
        traces: [%Trace{param: "value"}, %Trace{param: "spectrum", pick: {:index, 2}}]
      }

      plot = PlotDB.init(module, :historical, spec)
      assert plot.option._gaps == %{gaps: [], fallback: %{0 => 2_000}}

      SecNodes.record_span!(%{
        id: Ecto.UUID.generate(),
        sec_node_id: node.uuid,
        started_at: at(0),
        alive_until: at(10),
        ended_at: at(10),
        end_reason: :disconnected
      })

      plot = PlotDB.init(module, :historical, spec)
      assert %{gaps: [[g0, nil | _]]} = plot.option._gaps
      assert g0 == ms(10)
    end

    test "nothing resolved falls back to the generic plot" do
      {_node, module} = module_with([{"value", @double}])
      spec = %LinesPlot{traces: [%Trace{param: "missing"}]}

      assert PlotDB.init(module, :historical, spec) == PlotDB.init(module, :historical)
    end
  end

  test "a generic struct plot's live update still lands on its own series" do
    struct = %{"type" => "struct", "members" => %{"x" => @double, "y" => @double}}
    {_node, module} = module_with([{"value", struct}])
    plot = PlotDB.init(module, :live)

    %{seriesUpdates: updates} = PlotDB.trace_updates(plot, [{%{"y" => 5.0}, 1000}], "value")
    y_index = Enum.find_index(plot.option.series, &(&1.name == "value.y"))

    assert Enum.any?(updates, &(&1.seriesIndex == y_index and &1.data == [[1000, 5.0]]))

    refute Enum.any?(
             updates,
             &(&1.seriesIndex == 0 and &1.data == [[1000, 5.0]] and y_index != 0)
           )
  end

  describe "array plot" do
    @mass_plot %ArrayPlot{
      labels: %LabelSource{param: "_mass", template: "m/z {}"},
      axis_name: "m/z"
    }

    test "labels the heatmap's index from the label source" do
      {_node, module} = module_with([{"value", @spectrum}, {"_mass", @spectrum}])
      insert(param(module, "value"), [[0.1, 0.2, 0.3]])
      insert(param(module, "_mass"), [Enum.map(1..10, &(&1 * 1.0))])

      plot = PlotDB.init(module, :historical, @mass_plot)

      assert plot.plot_type == :array_heatmap
      # all ten: rows added as the array grows keep their labels
      assert plot.option._indexLabels == Enum.map(1..10, &"m/z #{&1}")
      assert plot.option.yAxis.name == "m/z"
    end

    test "fewer labels than elements label what they cover" do
      {_node, module} = module_with([{"value", @spectrum}, {"_mass", @spectrum}])
      insert(param(module, "value"), [Enum.map(1..100, &(&1 * 1.0))])
      insert(param(module, "_mass"), [Enum.map(1..90, &(&1 * 1.0))])

      plot = PlotDB.init(module, :historical, @mass_plot)
      assert length(plot.option._indexLabels) == 90
    end

    test "a latest-reading plot is labelled only up to 4000 entries" do
      long = %{"type" => "array", "maxlen" => 20_000, "members" => %{"type" => "double"}}
      {_node, module} = module_with([{"value", long}, {"_mass", long}])
      insert(param(module, "value"), [Enum.map(1..3000, &(&1 * 1.0))])
      insert(param(module, "_mass"), [Enum.map(1..3000, &(&1 * 1.0))])

      plot = PlotDB.init(module, :historical, @mass_plot)
      assert plot.plot_type == :array_latest
      assert length(plot.option._indexLabels) == 3000
      assert plot.option.xAxis.name == "m/z"

      insert(param(module, "_mass"), [Enum.map(1..10_000, &(&1 * 1.0))])
      plot = PlotDB.init(module, :historical, @mass_plot)
      refute Map.has_key?(plot.option, :_indexLabels)
    end

    test "a rebuilt latest-reading plot reads its labels again" do
      {_node, module} = module_with([{"value", @spectrum}, {"_mass", @spectrum}])
      insert(param(module, "_mass"), [[1.0, 2.0]])

      rebuilt =
        param(module, "value")
        |> ArrayLatest.plot({[0.5, 0.6], 1000})
        |> PlotDB.put_index_labels(module, @mass_plot)

      assert rebuilt.option._indexLabels == ["m/z 1", "m/z 2"]
    end
  end
end
