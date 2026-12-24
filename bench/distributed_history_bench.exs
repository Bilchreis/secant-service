defmodule SecantServiceWeb.DistributedHistoryBenchTest do
  @moduledoc """
  The history of a distributed system with 3 nodes, 300 sessions, a node that stopped on the first day, and three
  weeks of readings, for a view of 30 parameters: how long opening it, a state
  within the same sessions and one in other sessions take. A state within the
  same sessions must take under 100 ms and use the index of the readings.

  Run with `mix test bench/distributed_history_bench.exs`.
  """
  use SecantService.DataCase, async: false

  import SecantService.Generators

  alias Ecto.Adapters.SQL
  alias SecantService.DistributedSystems
  alias SecantService.SecNodes
  alias SecantServiceWeb.SystemView.History.Run

  @moduletag timeout: 600_000
  @start ~U[2026-01-01 00:00:00.000000Z]
  @weeks 21 * 86_400
  @sessions 100
  @roles for i <- 0..9, do: "r#{i}"

  defmodule View do
    @moduledoc false
    use Phoenix.Component

    def system, do: "Bench"
    def versions, do: [0]
    def roles(0), do: %{}

    def view(0) do
      %SecantServiceWeb.SystemView{
        required: for(n <- ~w(a b c), i <- 0..9, into: %{}, do: {"#{n}#{i}", ["value"]}),
        body: &body/1
      }
    end

    def body(assigns), do: ~H""
  end

  setup do
    put_env(:systems, [View])
    known = %{system: "Bench", version: 0, description: nil, nodes: %{}, sessions: %{}}
    :ok = DistributedSystems.remember("bench", known)
    length = div(@weeks, @sessions)

    sessions =
      for {name, port} <- [{"a", 1}, {"b", 2}, {"c", 3}], i <- 0..(@sessions - 1), into: %{} do
        roles = Map.new(@roles, &{String.replace(&1, "r", name), &1})
        systems = %{"bench" => %{"system" => "Bench:0", "modules" => roles}}

        node =
          generate(
            sec_node(equipment_id: name, port: port, custom_properties: %{"systems" => systems})
          )

        ids =
          for role <- @roles do
            module = generate(sec_module(sec_node_id: node.uuid, name: role))
            generate(parameter(name: "value", module_id: module.id)).id
          end

        from = DateTime.add(@start, i * length)

        # a reading of each parameter every 30 s, and three recordings
        Repo.query!(
          """
          INSERT INTO readings (parameter_id, timestamp, value_float)
          SELECT p, $2::timestamptz + make_interval(secs => s), random()
          FROM unnest($1::bigint[]) AS p, generate_series(0, $3, 30) AS s
          """,
          [ids, from, length - 10],
          timeout: :infinity
        )

        for part <- 0..2 do
          part_from = DateTime.add(from, part * div(length, 3))
          record_span!(node, part_from, DateTime.add(part_from, div(length, 3) - 5))
        end

        {node.uuid, from}
      end

    early =
      generate(
        sec_node(
          equipment_id: "d",
          port: 4,
          custom_properties: %{
            "systems" => %{"bench" => %{"system" => "Bench:0", "modules" => %{"d0" => "r0"}}}
          }
        )
      )

    generate(sec_module(sec_node_id: early.uuid, name: "r0"))
    record_span!(early, @start, DateTime.add(@start, 3600))
    sessions = Map.put(sessions, early.uuid, @start)
    :ok = DistributedSystems.remember("bench", %{known | sessions: sessions})

    Repo.query!(
      "SELECT compress_chunk(c, if_not_compressed => true) FROM show_chunks('readings') c",
      [],
      timeout: :infinity
    )

    Repo.query!("ANALYZE", [], timeout: :infinity)
    :ok
  end

  defp ms(fun) do
    times =
      for _ <- 1..7 do
        {us, _} = :timer.tc(fun)
        us / 1000
      end

    Enum.at(Enum.sort(times), 3)
  end

  test "opening and reading states" do
    params = %{"path" => "bench", "at" => DateTime.to_iso8601(DateTime.add(@start, 20, :day))}
    {:ok, %{source: source, view: view, at: at}} = Run.open(params)
    assert length(view.ids) == 30
    assert map_size(view.nodes) == 4

    same = fn -> Run.shown(view, Run.read(source, view, at - 600_000).()) end
    other = fn -> Run.shown(view, Run.read(source, view, at - 86_400_000).()) end
    assert {%{key: key}, readings} = same.()
    assert {key, map_size(readings)} == {view.key, 30}
    assert {%{key: other_key}, _} = other.()
    assert other_key != view.key

    {_, queries} = count_queries(same)
    state = ms(same)

    IO.puts("""

    opening:             #{Float.round(ms(fn -> Run.open(params) end), 1)} ms
    state:               #{Float.round(state, 1)} ms, #{queries} query
    state, new sessions: #{Float.round(ms(other), 1)} ms
    """)

    assert queries == 1
    assert state < 100

    query = SecNodes.latest_readings_query(view.ids, at: DateTime.from_unix!(at, :millisecond))
    plan = SQL.explain(Repo, :all, query)
    # a compressed chunk is read whole only inside a segment of its parameter
    refute plan =~ ~r/Seq Scan on (_hyper|readings)/
  end
end
