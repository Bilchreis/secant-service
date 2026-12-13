defmodule SecantServiceWeb.NodeBrowserAcquisitionsTest do
  use SecantServiceWeb.ConnCase, async: true

  alias SecantService.SecNodes

  @t0 ~U[2026-12-08 10:00:00.000000Z]

  defp cycle(node, attrs) do
    SecNodes.record_acquisition_cycle!(
      Map.merge(
        %{id: Ecto.UUID.generate(), sec_node_id: node.uuid, controller: "queue", started_at: @t0},
        Map.new(attrs)
      )
    )
  end

  defp done(node, attrs) do
    cycle(
      node,
      Map.merge(
        %{
          state: :done,
          complete: true,
          ended_at: DateTime.add(@t0, 12, :second),
          end_status_code: 100,
          end_status_text: "done",
          sample_count: 1200,
          data_bytes: 4096
        },
        Map.new(attrs)
      )
    )
  end

  defp channel(cycle, role) do
    SecNodes.store_acquisition_channel_data!(%{
      cycle_id: cycle.id,
      role: role,
      channel: "queue_#{role}",
      datainfo: %{"type" => "array"},
      elementtype: "<f8",
      len: [1],
      data: <<1.0::float-little-64>>,
      thin: <<1.0::float-little-64>>,
      thin_stride: 1,
      byte_size: 16
    })
  end

  # a controller `queue` with channels `t` and `spec`, both with `get_data`
  defp acquisition_node do
    node = generate(sec_node(equipment_id: "ftir"))

    generate(
      sec_module(
        sec_node_id: node.uuid,
        name: "queue",
        interface_classes: ["AcquisitionController"],
        custom_properties: %{
          "acquisition_channels" => %{"t" => "queue_t", "spec" => "queue_spec"}
        }
      )
    )

    for role <- ["t", "spec"] do
      module =
        generate(
          sec_module(
            sec_node_id: node.uuid,
            name: "queue_#{role}",
            interface_classes: ["AcquisitionChannel"]
          )
        )

      Ash.create!(SecantService.SecNodes.Command, %{
        module_id: module.id,
        name: "get_data",
        result: %{"type" => "array", "members" => %{"type" => "double"}}
      })
    end

    node
  end

  test "a session with cycles lists them newest first" do
    node = acquisition_node()

    cycles =
      for minutes <- [0, 10, 20] do
        cycle = done(node, started_at: DateTime.add(@t0, minutes, :minute), ended_at: nil)
        channel(cycle, "t")
        channel(cycle, "spec")
        cycle
      end

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#acquisition-cycles")

    ids =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#acquisition-cycles > tr")
      |> LazyHTML.attribute("id")

    assert ids == cycles |> Enum.reverse() |> Enum.map(&"cycle-#{&1.id}")

    [newest | _] = Enum.reverse(cycles)
    assert has_element?(view, "#cycle-#{newest.id}", "queue")
    assert has_element?(view, "#cycle-#{newest.id}", "1 200")
    assert has_element?(view, "#cycle-#{newest.id}", "spec")
    refute has_element?(view, "#cycle-#{newest.id} [data-marker]")
  end

  test "a session without cycles has no acquisitions section" do
    node = acquisition_node()

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    refute has_element?(view, "#acquisition-cycles")
  end

  test "running, truncated, incomplete and catch-up cycles are marked" do
    node = acquisition_node()

    running = cycle(node, controller: "queue", started_at: DateTime.add(@t0, 1, :hour))

    truncated = done(node, truncated: true, catch_up: true)
    channel(truncated, "t")
    channel(truncated, "spec")

    incomplete = done(node, complete: false, started_at: DateTime.add(@t0, 1, :minute))
    channel(incomplete, "t")

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#cycle-#{running.id} [data-role=running]")
    assert has_element?(view, "#cycle-#{truncated.id} [data-marker=truncated]")
    assert has_element?(view, "#cycle-#{truncated.id} [data-marker=catch-up]")
    assert has_element?(view, "#cycle-#{incomplete.id} [data-marker=incomplete]", "missing spec")
    refute has_element?(view, "#cycle-#{incomplete.id} [data-marker=truncated]")
  end

  test "a broadcast updates a pending cycle in place" do
    node = acquisition_node()
    pending = cycle(node, state: :pending, ended_at: DateTime.add(@t0, 5, :second))

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert has_element?(view, "#cycle-#{pending.id} [data-marker=pending]")

    done(node, id: pending.id, sample_count: 77)
    channel(pending, "t")
    channel(pending, "spec")

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.acquisition_cycles(node.uuid),
      {:acquisition_cycle, node.uuid, pending.id}
    )

    refute has_element?(view, "#cycle-#{pending.id} [data-marker=pending]")
    assert has_element?(view, "#cycle-#{pending.id}", "77")
    assert has_element?(view, "#cycle-#{pending.id}", "spec")
    assert view |> element("#acquisition-cycles") |> render() =~ "cycle-#{pending.id}"
  end

  test "a live session's first cycle shows the section" do
    node = acquisition_node()

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
    refute has_element?(view, "#acquisition-cycles")

    running = cycle(node, [])

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.acquisition_cycles(node.uuid),
      {:acquisition_cycle, node.uuid, running.id}
    )

    assert has_element?(view, "#cycle-#{running.id} [data-role=running]")
  end

  test "older cycles load a page at a time" do
    node = acquisition_node()

    for minutes <- 1..51,
        do: done(node, started_at: DateTime.add(@t0, minutes, :minute), ended_at: nil)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    assert rows(view) == 50
    view |> element("#more-cycles") |> render_click()
    assert rows(view) == 51
    refute has_element?(view, "#more-cycles")
  end

  test "an inactive session's unfinished cycles are not shown as running" do
    node = acquisition_node()
    open = cycle(node, started_at: DateTime.add(@t0, 1, :minute))
    pending = cycle(node, controller: "other", state: :pending, ended_at: @t0)
    SecNodes.archive_sec_node!(node)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

    refute has_element?(view, "[data-role=running]")
    refute has_element?(view, "[data-marker=pending]")
    assert has_element?(view, "#cycle-#{open.id} [data-role=unfinished]")
    assert has_element?(view, "#cycle-#{open.id} [data-marker=unfinished]")
    assert has_element?(view, "#cycle-#{pending.id} [data-marker=unfinished]")
  end

  test "a change to a cycle older than the loaded pages is not shown at the top" do
    node = acquisition_node()
    old = done(node, started_at: @t0, ended_at: nil)

    for minutes <- 1..50,
        do: done(node, started_at: DateTime.add(@t0, minutes, :minute), ended_at: nil)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
    refute has_element?(view, "#cycle-#{old.id}")

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.acquisition_cycles(node.uuid),
      {:acquisition_cycle, node.uuid, old.id}
    )

    refute has_element?(view, "#cycle-#{old.id}")
    assert rows(view) == 50

    view |> element("#more-cycles") |> render_click()
    assert has_element?(view, "#cycle-#{old.id}")
  end

  test "a change to a cycle of the next page with the same start is not shown at the top" do
    node = acquisition_node()
    [low, high] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])

    for minutes <- 1..49,
        do: done(node, started_at: DateTime.add(@t0, minutes, :minute), ended_at: nil)

    # same start; page order puts the higher id first, so `low` is on page 2
    done(node, id: high, controller: "a", started_at: @t0, ended_at: nil)
    done(node, id: low, controller: "b", started_at: @t0, ended_at: nil)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
    assert has_element?(view, "#cycle-#{high}")
    refute has_element?(view, "#cycle-#{low}")

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.acquisition_cycles(node.uuid),
      {:acquisition_cycle, node.uuid, low}
    )

    refute has_element?(view, "#cycle-#{low}")
  end

  test "a session going inactive while open shows its unfinished cycles as such" do
    node = acquisition_node()
    open = cycle(node, [])
    {:ok, %{node_id: node_id}} = SecNodes.get_sec_node(node.uuid)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
    assert has_element?(view, "#cycle-#{open.id} [data-role=running]")

    SecNodes.archive_sec_node!(node)

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.node_services(),
      {:node_services_stopped, node_id}
    )

    refute has_element?(view, "[data-role=running]")
    assert has_element?(view, "#cycle-#{open.id} [data-role=unfinished]")
  end

  test "a session ended by its node reconnecting under a new uuid shows as inactive" do
    node = acquisition_node()
    open = cycle(node, [])
    {:ok, %{node_id: node_id}} = SecNodes.get_sec_node(node.uuid)

    {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
    assert has_element?(view, "#cycle-#{open.id} [data-role=running]")

    SecNodes.archive_sec_node!(node)

    Phoenix.PubSub.broadcast(
      SecantService.PubSub,
      SecantService.Topics.node_services(),
      {:node_services_ready, node_id, Ecto.UUID.generate()}
    )

    assert has_element?(view, "#cycle-#{open.id} [data-role=unfinished]")
  end

  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#acquisition-cycles > tr")
    |> Enum.count()
  end

  describe "a cycle as the session interval" do
    defp ms(t), do: DateTime.to_unix(t, :millisecond)

    defp bar_interval(view) do
      doc = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#session-interval")

      {doc |> LazyHTML.attribute("data-from") |> hd(),
       doc |> LazyHTML.attribute("data-to") |> hd()}
    end

    # the session recorded 09:00-12:00
    defp recorded_node do
      node = acquisition_node()
      record_span!(node, DateTime.add(@t0, -1, :hour), DateTime.add(@t0, 2, :hour))
      node
    end

    test "a finished cycle sets the interval to its start and end" do
      node = recorded_node()

      finished =
        done(node,
          started_at: DateTime.add(@t0, 5, :minute),
          ended_at: DateTime.add(@t0, 73, :minute)
        )

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      view |> element("#cycle-#{finished.id}-interval") |> render_click()

      from = ms(finished.started_at)
      to = ms(finished.ended_at)
      assert_push_event(view, "session-interval", %{from: ^from, to: ^to})
      assert bar_interval(view) == {to_string(from), to_string(to)}

      path = assert_patch(view)

      assert path =~
               "from=" <>
                 URI.encode_www_form(
                   DateTime.to_iso8601(finished.started_at |> DateTime.truncate(:millisecond))
                 )

      assert path =~
               "to=" <>
                 URI.encode_www_form(
                   DateTime.to_iso8601(finished.ended_at |> DateTime.truncate(:millisecond))
                 )
    end

    test "a running cycle sets it from its start to the session's end" do
      node = recorded_node()
      running = cycle(node, started_at: DateTime.add(@t0, 1, :hour))
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      view |> element("#cycle-#{running.id}-interval") |> render_click()

      assert bar_interval(view) ==
               {to_string(ms(running.started_at)), to_string(ms(DateTime.add(@t0, 2, :hour)))}
    end

    test "a cycle outside the session is cut to it" do
      node = recorded_node()

      early =
        done(node,
          started_at: DateTime.add(@t0, -2, :hour),
          ended_at: DateTime.add(@t0, -30, :minute)
        )

      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      view |> element("#cycle-#{early.id}-interval") |> render_click()

      assert bar_interval(view) ==
               {to_string(ms(DateTime.add(@t0, -1, :hour))),
                to_string(ms(DateTime.add(@t0, -30, :minute)))}
    end

    test "a cycle after the session the page opened on uses the session as it is now" do
      node = recorded_node()
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      # the node recorded again after the page opened, 12:30-13:30, and a
      # cycle ran then
      record_span!(node, DateTime.add(@t0, 150, :minute), DateTime.add(@t0, 210, :minute))
      from = ms(DateTime.add(@t0, 160, :minute))
      to = ms(DateTime.add(@t0, 170, :minute))

      render_click(view, "cycle_interval", %{"from" => to_string(from), "to" => to_string(to)})

      assert_push_event(view, "session-interval", %{from: ^from, to: ^to})
      assert bar_interval(view) == {to_string(from), to_string(to)}
    end

    test "malformed times leave the interval as it is" do
      node = recorded_node()
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")
      whole = bar_interval(view)

      for params <- [%{"from" => "soon"}, %{"from" => 1}, %{"from" => ["1"]}, %{}] do
        render_click(view, "cycle_interval", params)
      end

      for params <- [%{"from" => "1", "to" => "2"}, %{}] do
        render_click(view, "interval_end", params)
      end

      assert bar_interval(view) == whole
    end

    test "an end it cannot read is the session's end" do
      node = recorded_node()
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      render_click(view, "cycle_interval", %{"from" => to_string(ms(@t0)), "to" => ["2"]})

      assert bar_interval(view) ==
               {to_string(ms(@t0)), to_string(ms(DateTime.add(@t0, 2, :hour)))}
    end

    test "a session without recording spans offers no such action" do
      node = acquisition_node()
      finished = done(node, [])
      {:ok, view, _html} = live(build_conn(), "/browse/node/#{node.uuid}")

      assert has_element?(view, "#cycle-#{finished.id}")
      refute has_element?(view, "#cycle-#{finished.id}-interval")

      # however the browser came to send it
      render_click(view, "cycle_interval", %{"from" => "1", "to" => "2"})
      refute has_element?(view, "#session-interval")
    end
  end
end
