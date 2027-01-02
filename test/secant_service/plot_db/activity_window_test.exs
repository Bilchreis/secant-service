defmodule SecantService.PlotDB.ActivityWindowTest do
  @moduledoc """
  The activity of a window, from stored status readings. Windows over 12 h
  read the status aggregates, so these tests run outside the sandbox and
  use times after every view's watermark (see
  `SecantService.AggregateHelpers`): the raw-path tests read nothing from
  the views, the aggregate-path tests refresh them first.
  """
  use ExUnit.Case, async: false

  import SecantService.AggregateHelpers

  alias SecantService.Generators
  alias SecantService.PlotDB.Activity
  alias SecantService.PlotDB.Aggregates
  alias SecantService.PlotDB.History
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.AggregateViews
  alias SecantService.SecNodes.Reading.Storage

  setup_all :setup_aggregates

  @status %{
    "type" => "tuple",
    "members" => [
      %{
        "type" => "enum",
        "members" => %{"IDLE" => 100, "PREPARED" => 150, "BUSY" => 300, "ERROR" => 400}
      },
      %{"type" => "string"}
    ]
  }

  # a controller's status on a new node, with the node; deleted in on_exit
  defp controller! do
    {node, param} =
      Generators.node_with_parameter(
        node: [equipment_id: "aggregates_#{System.unique_integer([:positive])}"],
        datainfo: @status,
        name: "status"
      )

    on_exit({SecantService.AggregateHelpers, :cleanup}, fn ->
      unboxed(fn ->
        Repo.query!("DELETE FROM sec_nodes WHERE equipment_id LIKE 'aggregates\\_%'")
        Enum.each(AggregateViews.views(), &refresh!/1)
      end)
    end)

    {node, param}
  end

  # after every view's watermark: nothing of the test is materialized
  # until it refreshes the views itself
  defp start do
    AggregateViews.views()
    |> Enum.map(&Aggregates.materialized_until/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> ~U[2032-01-01 00:00:00Z] end)
    |> fresh_start()
  end

  defp source(node, param, cycles? \\ false),
    do: %{sec_node_id: node.uuid, controller: "ctrl", status_parameter: param, cycles?: cycles?}

  defp status!(param, start, readings) do
    insert!(param, for({s, code} <- readings, do: {[code, "t#{code}"], at(start, s)}))
  end

  defp at(start, s), do: DateTime.add(start, round(s * 1000), :millisecond)
  defp ms(start, s), do: DateTime.to_unix(at(start, s), :millisecond)

  describe "the raw path" do
    test "a window inside a finished acquisition reports its true start and end" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        # 1 s polling: IDLE, then BUSY for an hour, then IDLE
        status!(param, start, [{-1, 100}] ++ for(s <- 0..3599, do: {s, 300}) ++ [{3600, 100}])

        %{entries: entries, aggregated: false} =
          Activity.window(source(node, param), ms(start, 1800), ms(start, 2400))

        assert entries == [[ms(start, 0), ms(start, 3600), "acq", nil]]
      end)
    end

    test "a window starting in a hold that began before it" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        status!(param, start, [{0, 100}, {10, 300}, {60, 150}, {240, 300}, {300, 400}])

        assert %{entries: [[t0, t1, "held", nil]]} =
                 Activity.window(source(node, param), ms(start, 120), ms(start, 180))

        assert {t0, t1} == {ms(start, 60), ms(start, 240)}

        # the acquisition after it keeps its end status
        assert %{entries: [_, [_, _, "acq", ["ERROR", "t400"]], _]} =
                 Activity.window(source(node, param), ms(start, 120), ms(start, 400))
      end)
    end

    test "a code that isn't a small number is no code" do
      unboxed(fn ->
        start = start()
        {_node, param} = controller!()
        junk = ["300", nil, Integer.pow(10, 400), 1_000_000]

        status!(
          param,
          start,
          [{0, 100}] ++ for({code, i} <- Enum.with_index(junk, 1), do: {i, code}) ++ [{9, 300.0}]
        )

        assert [{t0, 100, _}, {t1, 300, _}] =
                 Activity.transitions(param.id, ms(start, 0), ms(start, 10))

        assert {t0, t1} == {ms(start, 0), ms(start, 9)}
      end)
    end

    test "the state isn't carried across a recording gap, and a resume isn't swallowed" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        Generators.record_span!(node, at(start, -100), at(start, 10), end_reason: :disconnected)
        Generators.record_span!(node, at(start, 20), at(start, 1000), end_reason: :stopped)
        # a later span: the time after the last span is a gap only once it is in the past
        Generators.record_span!(node, at(start, 2000), at(start, 3000), end_reason: :stopped)
        status!(param, start, [{0, 300}, {25, 150}])

        # BUSY, gap, PREPARED: not a hold, idle
        assert %{entries: [[t0, t1, "idle", nil]]} =
                 Activity.window(source(node, param), ms(start, 30), ms(start, 40))

        assert {t0, t1} == {ms(start, 25), ms(start, 1000)}

        # the acquisition ends at the gap, and the reading after it starts again
        assert %{entries: [[a0, a1, "acq", nil], [b0, _, "idle", nil]]} =
                 Activity.window(source(node, param), ms(start, 0), ms(start, 40))

        assert {a0, a1, b0} == {ms(start, 0), ms(start, 10), ms(start, 25)}
      end)
    end

    test "IDLE, gap, IDLE resumes after the gap" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        Generators.record_span!(node, at(start, -100), at(start, 10), end_reason: :disconnected)
        Generators.record_span!(node, at(start, 20), at(start, 1000), end_reason: :stopped)
        status!(param, start, [{0, 100}, {25, 100}])

        assert %{entries: [[_, t1, "idle", nil], [t2, _, "idle", nil]]} =
                 Activity.window(source(node, param), ms(start, 0), ms(start, 40))

        assert {t1, t2} == {ms(start, 10), ms(start, 25)}
      end)
    end

    test "unchanged rows collapse to transitions, and unreadable rows are skipped" do
      unboxed(fn ->
        start = start()
        {_node, param} = controller!()
        status!(param, start, for(s <- 0..9, do: {s, 300}) ++ for(s <- 10..19, do: {s, 100}))
        insert_sql!(param, "value_json", ~s|'{"value": ["x", "y"]}'::jsonb|, at(start, 12))

        insert_sql!(
          param,
          "value_json",
          ~s|'{"type": "tuple", "json": "x"}'::jsonb|,
          at(start, 13)
        )

        assert Activity.transitions(param.id, ms(start, 0), ms(start, 30)) == [
                 {ms(start, 0), 300, "t300"},
                 {ms(start, 10), 100, "t100"}
               ]
      end)
    end
  end

  describe "the aggregate path" do
    defp refresh_states!(start, hours) do
      to = DateTime.add(start, hours, :hour)
      refresh!("reading_member_states_1m", start, to)
      refresh!("reading_member_states_1h", start, to)
    end

    test "a 4-hour acquisition sent only on change is one run across its empty buckets" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        status!(param, start, [{0, 100}, {3600, 300}, {5 * 3600, 100}])
        refresh_states!(start, 48)

        %{entries: entries, aggregated: true} =
          Activity.window(source(node, param), ms(start, 1), ms(start, 40 * 3600))

        assert [[_, _, "idle", nil], [r0, r1, "run", nil], [_, _, "idle", nil]] = entries
        assert {r0, r1} == {ms(start, 3600), ms(start, 5 * 3600)}
      end)
    end

    test "single shots: runs with the cycles' counts, or nil without cycles, and the raw tail" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()

        # a 4 s acquisition every 10 minutes for 3 days
        shots = for k <- 0..(3 * 144 - 1), do: k * 600
        status!(param, start, Enum.flat_map(shots, &[{&1, 300}, {&1 + 4, 100}]))
        # materialized only up to 2 days: the last day is the raw tail
        refresh_states!(start, 48)

        for s <- shots do
          SecNodes.record_acquisition_cycle!(%{
            id: Ecto.UUID.generate(),
            sec_node_id: node.uuid,
            controller: "ctrl",
            started_at: at(start, s),
            ended_at: at(start, s + 4),
            state: :done
          })
        end

        window = fn cycles? ->
          Activity.window(source(node, param, cycles?), ms(start, 0), ms(start, 3 * 86_400))
        end

        %{entries: entries, aggregated: true} = window.(true)
        assert length(entries) <= 1000
        runs = for [_, _, "run", extra] <- entries, do: extra
        assert runs != []
        # every shot is counted once, in some run
        assert runs |> Enum.map(fn [n, _] -> n end) |> Enum.sum() == length(shots)
        assert runs |> Enum.map(fn [_, d] -> d end) |> Enum.sum() == length(shots) * 4000

        # the tail day is read raw, so its last shot ends exactly
        assert List.last(entries) |> Enum.at(0) == ms(start, List.last(shots) + 4)

        %{entries: without} = window.(false)
        extras = for [_, _, "run", extra] <- without, do: extra
        assert extras != []
        assert Enum.all?(extras, &is_nil/1)
      end)
    end

    test "30 days of single shots use the hourly view and stay within the budget" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        shots = for k <- 0..(30 * 144 - 1), do: k * 600
        status!(param, start, Enum.flat_map(shots, &[{&1, 300}, {&1 + 4, 100}]))
        refresh_states!(start, 31 * 24)

        %{entries: entries, aggregated: true} =
          Activity.window(source(node, param), ms(start, 0), ms(start, 30 * 86_400))

        assert length(entries) <= 1000
        assert Enum.any?(entries, &match?([_, _, "run", _], &1))

        # its buckets are whole hours: read from the hourly view
        assert rem(History.bucket_width(30 * 86_400_000, 1000), 3_600_000) ==
                 0
      end)
    end
  end

  describe "what the plots are sent" do
    test "covered plots get _activity on their first load and in replies; others don't" do
      unboxed(fn ->
        start = start()
        {node, param} = controller!()
        status!(param, start, [{0, 100}, {10, 300}, {14, 100}])
        source = source(node, param)
        window = {:historical, ms(start, 0), ms(start, 60)}

        number_line = %{option: %{_gaps: %{gaps: []}, series: []}}
        acquisition = %{plot_type: :acquisition, option: %{series: []}}
        enum_plot = %{option: %{series: []}}

        assert %{option: %{_activity: %{entries: entries, aggregated: false, controller: "ctrl"}}} =
                 Activity.put(number_line, source, window)

        assert [[_, _, "idle", nil], [_, _, "acq", nil], [_, nil, "idle", nil]] = entries
        assert %{option: %{_activity: _}} = Activity.put(acquisition, source, window)
        assert Activity.put(enum_plot, source, window) == enum_plot
        assert Activity.put(number_line, nil, window) == number_line

        with_activity = Activity.put(number_line, source, window)

        from = ms(start, 0)
        to = ms(start, 60)

        assert %{activity: %{entries: [_ | _], aggregated: false, from: ^from, to: ^to}} =
                 Activity.reply(with_activity, source, {from, to})

        assert Activity.reply(with_activity, nil, {ms(start, 0), ms(start, 60)}) == %{}
        assert Activity.reply(enum_plot, source, {ms(start, 0), ms(start, 60)}) == %{}

        # a live load: no writer running, nothing pending
        assert %{entries: [_ | _]} =
                 Activity.window(source, ms(start, 0), ms(start, 60), live: true)
      end)
    end

    test "a live load adds the readings the writer hasn't stored yet" do
      param = %SecantService.SecNodes.Parameter{id: 1, datainfo: @status}
      at = ~U[2026-12-12 10:00:00.000000Z]

      rows =
        for {code, s} <- [{100, 0}, {300, 5}] do
          Storage.to_row(
            [code, "x"],
            param,
            DateTime.add(at, s),
            %{}
          )
        end

      t = DateTime.to_unix(at, :millisecond)
      assert Activity.pending_events(rows, t) == [{t + 5000, 300, "x"}]

      assert Activity.intervals(Activity.pending_events(rows, t), %{state: :idle, since: t - 1000}) ==
               [[t - 1000, t + 5000, "idle", nil], [t + 5000, nil, "acq", nil]]
    end
  end
end
