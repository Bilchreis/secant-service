defmodule SecantServiceWeb.SystemViewFixtures do
  @moduledoc """
  Descriptions of nodes with SECoP systems for the system view tests: a power
  supply `mag5t_x` in a vector magnet `mag5t`, an older power supply without
  a view, a gas manifold and a queue.
  """
  import SecantService.NodeFixtures

  @modules %{
    "magcur_x" => ~w(value status target control_active),
    "magvolt_x" => ~w(value),
    "magcur_old" => ~w(value status target),
    "manifold1" => ~w(value status)
  }

  @systems %{
    mag5t_x: %{
      system: "PowerSupply:0",
      description: "X axis",
      modules: %{current: "magcur_x", voltage: "magvolt_x"}
    },
    mag5t: %{system: "VectorMagnet:0", modules: %{X: "mag5t_x"}},
    old_ps: %{system: "PowerSupply:1", modules: %{current: "magcur_old"}}
  }

  def systems, do: @systems

  @doc "A raw description of a node with systems (default: the power supply and magnet)."
  def description(node_id, systems \\ @systems, modules \\ @modules) do
    "eq-sv-#{elem(node_id, 1)}"
    |> raw_description(modules)
    |> then(&if(systems, do: put_systems(&1, systems), else: &1))
    |> put_accessible("magcur_x", :stop, %{datainfo: %{type: "command"}, description: "stop"})
    |> put_accessible("magcur_x", :control_active, %{
      datainfo: %{type: "bool"},
      readonly: false,
      description: "current mode"
    })
  end

  @bool %{type: "bool"}

  @doc """
  A raw description of a node with the gas manifold `gas1`: module
  `manifold1` with `valves` (bools, all optional), `value` (`pressure` and
  non-optional `valves`, writable here), `setpoint` (0..100) and `status`.
  """
  def manifold_description(node_id) do
    strict = %{type: "struct", members: %{v1: @bool, v2: @bool, v3: @bool}}

    "eq-gas-#{elem(node_id, 1)}"
    |> raw_description(%{"manifold1" => ~w(status)})
    |> put_systems(%{gas1: %{system: "GasManifold:0", modules: %{manifold: "manifold1"}}})
    |> put_accessible("manifold1", :valves, %{
      datainfo: Map.put(strict, :optional, ["v1", "v2", "v3"]),
      readonly: false,
      description: "valves"
    })
    |> put_accessible("manifold1", :value, %{
      datainfo: %{
        type: "struct",
        members: %{valves: strict, pressure: %{type: "double", min: 0, max: 100, unit: "mbar"}}
      },
      readonly: false,
      description: "value"
    })
    |> put_accessible("manifold1", :setpoint, %{
      datainfo: %{type: "double", min: 0, max: 100},
      readonly: false,
      description: "setpoint"
    })
  end

  @doc """
  A raw description of a node with the queue `queue1`: module `queue_mod`
  with `value` and the command `_move`, whose argument is a struct of `ids`
  (strings) and `position` (0 or 1).
  """
  def queue_description(node_id) do
    argument = %{
      type: "struct",
      members: %{
        ids: %{type: "array", members: %{type: "string"}, maxlen: 10},
        position: %{type: "int", min: 0, max: 1}
      }
    }

    "eq-queue-#{elem(node_id, 1)}"
    |> raw_description(%{"queue_mod" => ~w(value status)})
    |> put_systems(%{queue1: %{system: "SampleQueue:0", modules: %{queue: "queue_mod"}}})
    |> put_accessible("queue_mod", :_move, %{
      datainfo: %{type: "command", argument: argument},
      description: "move"
    })
  end

  @doc """
  Connects the manifold node like `SecantService.NodeFixtures.connect_node/3`,
  with struct values in its client table. Options go to the fake state
  machine (`notify: pid`).
  """
  def connect_manifold(node_id, opts \\ []) do
    raw = manifold_description(node_id)
    table = seed_node_table(node_id, raw)
    valves = %{v1: false, v2: true, v3: false}
    :ets.insert(table, {{:data_report, :manifold1, :valves}, [valves, %{t: 1.0}]})

    :ets.insert(
      table,
      {{:data_report, :manifold1, :value}, [%{valves: valves, pressure: 1.2}, %{t: 1.0}]}
    )

    state = node_state(node_id, raw)
    ExUnit.Callbacks.start_supervised!({SecantService.FakeNodeStatem, {node_id, state, opts}})
    broadcast("new_node", {:new_node, topic(node_id), state})
    state
  end

  @doc """
  A raw description of a node with the x–y test system `xy1` (`XYPlots:0`):
  `xy_x` (V) and `xy_y` (A) numbers, `xy_series` an enum (`up`, `down`),
  `xy_segment` an int, `xy_loop` a struct of `field` (T), `moment` and
  `label` (a string), and `xy_setpoint` with a `value` and a `target`.
  """
  def xy_description(node_id) do
    loop = %{
      type: "struct",
      members: %{
        field: %{type: "double", unit: "T"},
        moment: %{type: "double"},
        label: %{type: "string"}
      }
    }

    "eq-xy-#{elem(node_id, 1)}"
    |> raw_description(%{
      "xy_x" => ~w(value),
      "xy_y" => ~w(value),
      "xy_series" => ~w(value),
      "xy_segment" => ~w(value),
      "xy_loop" => ~w(value),
      "xy_setpoint" => ~w(value target)
    })
    |> put_systems(%{
      xy1: %{
        system: "XYPlots:0",
        modules: %{
          x: "xy_x",
          y: "xy_y",
          series: "xy_series",
          segment: "xy_segment",
          loop: "xy_loop",
          setpoint: "xy_setpoint"
        }
      }
    })
    |> put_value("xy_x", %{type: "double", unit: "V"})
    |> put_value("xy_y", %{type: "double", unit: "A"})
    |> put_value("xy_series", %{type: "enum", members: %{up: 0, down: 1}})
    |> put_value("xy_segment", %{type: "int", min: 0, max: 1000})
    |> put_value("xy_loop", loop)
  end

  defp put_value(raw, module, datainfo),
    do:
      put_accessible(raw, module, :value, %{
        datainfo: datainfo,
        readonly: true,
        description: "value"
      })

  def put_accessible(raw, name, param, data) do
    if Map.has_key?(raw.modules, String.to_atom(name)),
      do: put_in(raw, [:modules, String.to_atom(name), :accessibles, param], data),
      else: raw
  end
end
