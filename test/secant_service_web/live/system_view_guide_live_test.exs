defmodule SecantServiceWeb.SystemViewGuideLiveTest do
  @moduledoc """
  The complete examples of `guides/system-views.md` for setups that vary,
  compiled from the guide's text and shown on the pages: a hotel whose slot
  needs a potentiostat, expects a temperature control and may have a pressure
  sensor, spread over the nodes that provide them. The first example is
  rendered by itself.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import SecantServiceWeb.SystemViewFixtures, only: [put_accessible: 4]

  alias SecantService.NodeManager
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.DistributedSystems

  @guide "guides/system-views.md"
  @external_resource @guide
  @namespace "SecantServiceWeb.SystemViewGuideExamples"

  setup_all do
    # the fenced blocks that are whole definitions
    modules =
      for [_, code] <- Regex.scan(~r/^```elixir\n(defmodule .*?)^```$/ms, File.read!(@guide)),
          code =~ ~r/^defmodule HZB\.Systems\.(PowerSupply|BatterySlot|BatteryHotel) do/,
          {module, _bytecode} <-
            code |> String.replace("HZB.Systems.", @namespace <> ".") |> Code.compile_string(),
          do: module

    on_exit(fn ->
      for module <- modules do
        :code.purge(module)
        :code.delete(module)
      end
    end)

    assert length(modules) == 3
    {:ok, modules: modules}
  end

  setup %{modules: modules} do
    previous = Application.fetch_env(:secant_service, :systems)
    Application.put_env(:secant_service, :systems, modules)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:secant_service, :systems, value)
        :error -> Application.delete_env(:secant_service, :systems)
      end
    end)

    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())

    {:ok,
     potentiostat: unique_node_id(), temperature: unique_node_id(), pressure: unique_node_id()}
  end

  # the part of `hotel1.slot1` a node provides
  defp part(:potentiostat),
    do: {%{slot1: slot(%{potentiostat: "channel1"})}, %{"channel1" => ~w(value status)}}

  defp part(:temperature) do
    {%{
       slot1: slot(%{temperature: "control1"}),
       control1: %{system: "Control:0", modules: %{sensor: "sensor1", heater: "heater1"}}
     }, %{"sensor1" => ~w(value), "heater1" => ~w(value target)}}
  end

  defp part(:pressure), do: {%{slot1: slot(%{pressure: "gauge1"})}, %{"gauge1" => ~w(value)}}

  defp slot(modules), do: %{system: "BatterySlot:0", modules: modules}
  @hotel %{system: "BatteryHotel:0", modules: %{slot1: "slot1"}}

  defp description(node_id, kind) do
    {systems, modules} = part(kind)

    "SOTEX_#{kind}_#{elem(node_id, 1)}"
    |> raw_description(modules)
    |> put_systems(Map.put(systems, :hotel1, @hotel))
    |> then(fn raw ->
      if kind == :potentiostat,
        do:
          put_accessible(raw, "channel1", :stop, %{
            datainfo: %{type: "command"},
            description: "stop"
          }),
        else: raw
    end)
  end

  defp start(ctx, kind) do
    node_id = ctx[kind]
    connect_node(node_id, description(node_id, kind), notify: self())
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
  end

  # the plots of the open page that still load would be cancelled in the middle
  # of a query, which takes the connection all share in a test
  defp stop(ctx, kind, view) do
    render_async(view, 2_000)
    node_id = ctx[kind]
    remove_node(node_id)
    assert :ok = NodeManager.sync_nodes!()
    assert_receive {:node_services_stopped, ^node_id}, 5_000
  end

  defp assembled(count) do
    eventually(fn ->
      Enum.find(DistributedSystems.list(), &(length(&1.contributors) == count))
    end)
  end

  @slot "/distributed/hotel1.slot1"

  test "the tab stays current when only the open slot loses its view, then the hotel", ctx do
    for kind <- [:potentiostat, :temperature], do: start(ctx, kind)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, @slot)
    current = "#system-tabs [aria-current=page]"
    assert has_element?(view, current, "hotel1")

    stop(ctx, :potentiostat, view)
    eventually(fn -> has_element?(view, "#system-unavailable") end)
    assert has_element?(view, current, "hotel1")

    stop(ctx, :temperature, view)
    assembled(0)
    eventually(fn -> has_element?(view, current <> "[data-connected=false]", "hotel1") end)
  end

  test "expected parts are counted as missing until their node connects", ctx do
    start(ctx, :potentiostat)
    start(ctx, :pressure)
    assembled(2)

    {:ok, view, _html} = live(ctx.conn, @slot)
    assert has_element?(view, "#slot-body")
    assert has_element?(view, "#system-missing-parts[data-count='2']", "2 parts missing")
    assert has_element?(view, "#system-missing-parts", "temperature.heater, temperature.sensor")
    # the drawing's part once as a whole, the field for itself
    assert has_element?(view, "#slot-body g.sv-part[data-part=missing] > .sv-part-mark")
    assert has_element?(view, "#slot-body form[data-part=missing] input[disabled]")
    refute has_element?(view, "#slot-body [data-part=absent]")

    start(ctx, :temperature)
    eventually(fn -> not has_element?(view, "#system-missing-parts") end)
    refute has_element?(view, "#slot-body [data-part]")
    assert has_element?(view, "#slot-body form input[name=value]:not([disabled])")
  end

  test "an optional part is faint and not counted, and marked once its node left", ctx do
    start(ctx, :potentiostat)
    start(ctx, :temperature)
    assembled(2)

    {:ok, view, _html} = live(ctx.conn, @slot)
    assert has_element?(view, "#slot-body g.sv-part[data-part=absent]")
    refute has_element?(view, "#system-missing-parts")

    start(ctx, :pressure)
    eventually(fn -> not has_element?(view, "#slot-body [data-part]") end)

    stop(ctx, :pressure, view)
    eventually(fn -> has_element?(view, "#system-missing-parts[data-count='1']", "pressure") end)
    name = "SOTEX_pressure_#{elem(ctx.pressure, 1)}"
    assert has_element?(view, "#slot-body g.sv-part[data-part=missing] title", name)
  end

  test "the page of a slot without its potentiostat names the role, and opens with it", ctx do
    start(ctx, :temperature)
    address = topic(ctx.temperature)

    {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{address}/slot1")
    assert has_element?(view, "[data-lacking] [data-role=potentiostat]", "does not provide")

    # its node makes the hotel a distributed one: nothing on the page to lose
    start(ctx, :potentiostat)
    assert_redirect(view, @slot, 2_000)
    {:ok, view, _html} = live(ctx.conn, @slot)
    assert has_element?(view, "#slot-body")
  end

  test "a required role that went with its node is named with it, until it returns", ctx do
    for kind <- [:potentiostat, :temperature, :pressure], do: start(ctx, kind)
    assembled(3)
    {:ok, view, _html} = live(ctx.conn, @slot)
    assert has_element?(view, "#slot-body")

    stop(ctx, :potentiostat, view)
    name = "SOTEX_potentiostat_#{elem(ctx.potentiostat, 1)}"

    eventually(fn ->
      has_element?(view, "#system-unavailable [data-role=potentiostat]", name)
    end)

    assert has_element?(view, "#system-unavailable [data-missing]", name)

    # one that opens now says the same
    {:ok, other, _html} = live(ctx.conn, @slot)
    assert has_element?(other, "#system-unavailable [data-role=potentiostat]", name)

    start(ctx, :potentiostat)
    for v <- [view, other], do: eventually(fn -> has_element?(v, "#slot-body") end)
  end

  test "a role no node ever provided is said to be so", ctx do
    start(ctx, :temperature)
    start(ctx, :pressure)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, @slot)
    assert has_element?(view, "[data-role=potentiostat]", "no connected node provides")
    start(ctx, :potentiostat)
    eventually(fn -> has_element?(view, "#slot-body") end)
  end

  test "the view's own button follows the node of its role", ctx do
    start(ctx, :potentiostat)
    start(ctx, :temperature)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, @slot)
    node_id = ctx.potentiostat

    view |> element("#slot-stop") |> render_click()
    assert_receive {:fake_request, ^node_id, {:do, "channel1", "stop", _}}, 2_000

    # meant for another session: refused. One that names none is a stop, and
    # goes out
    stop = %{"role" => "potentiostat", "command" => "stop"}
    render_click(view, "sv_command", Map.put(stop, "session", Ecto.UUID.generate()))
    refute_receive {:fake_request, _, {:do, _, _, _}}, 200
    render_click(view, "sv_command", stop)
    assert_receive {:fake_request, ^node_id, {:do, "channel1", "stop", _}}, 2_000

    state =
      node_state(
        node_id,
        description(node_id, :potentiostat),
        SecantService.NodeSupervisor.running_uuid(node_id)
      )

    broadcast("state_change", {:state_change, topic(node_id), %{state | state: :disconnected}})
    eventually(fn -> has_element?(view, "#slot-stop[disabled][title='Last value only']") end)
    # the other node goes on
    assert has_element?(view, "#system-connection", "partly connected")
    assert has_element?(view, "#slot-body form input[name=value]:not([disabled])")
  end

  test "the argument typed for a command outlasts the time without a view", ctx do
    start(ctx, :potentiostat)
    start(ctx, :temperature)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, @slot)

    arg = fn ->
      :sys.get_state(view.pid).socket.assigns.sys.drafts[{:cmd, "potentiostat", "stop"}]
    end

    typed = fn session ->
      %{"role" => "potentiostat", "session" => session, "command" => "stop", "arg" => "[1, 2"}
    end

    render_change(view, "sv_validate", typed.(Ecto.UUID.generate()))
    assert arg.() == nil
    uuid = SecantService.NodeSupervisor.running_uuid(ctx.potentiostat)
    render_change(view, "sv_validate", typed.(uuid))
    assert %{text: "[1, 2"} = arg.()

    # the temperature node claims the potentiostat's role as well, for a while
    {systems, modules} = part(:temperature)
    clash = put_in(systems.slot1.modules[:potentiostat], "control1")
    raw = description(ctx.temperature, :temperature)
    change_description(ctx.temperature, put_systems(raw, Map.put(clash, :hotel1, @hotel)))
    assert map_size(modules) == 2
    eventually(fn -> has_element?(view, "#system-unavailable") end)

    change_description(ctx.temperature, raw)
    eventually(fn -> has_element?(view, "#slot-body") end)
    assert %{text: "[1, 2"} = arg.()
  end

  test "a card of the hotel opens its slot, on one node and on several", ctx do
    start(ctx, :potentiostat)
    address = topic(ctx.potentiostat)
    {:ok, view, _html} = live(ctx.conn, ~p"/systems/#{address}/hotel1")
    refute has_element?(view, "#open-slot2")

    {:ok, slot, _html} =
      view
      |> element("#open-slot1")
      |> render_click()
      |> follow_redirect(ctx.conn, ~p"/systems/#{address}/slot1")

    assert has_element?(slot, "#slot-body")

    start(ctx, :temperature)
    assembled(2)
    {:ok, view, _html} = live(ctx.conn, "/distributed/hotel1")

    {:ok, slot, _html} =
      view |> element("#open-slot1") |> render_click() |> follow_redirect(ctx.conn, @slot)

    assert has_element?(slot, "#slot-body")
  end

  describe "of a recording" do
    # the potentiostat node's session, without a temperature control
    defp recording(modules \\ %{"slot1" => %{"potentiostat" => "channel1"}}) do
      systems =
        Map.new(modules, fn {name, m} ->
          {name, %{"system" => "BatterySlot:0", "modules" => m}}
        end)
        |> Map.put("hotel1", %{
          "system" => "BatteryHotel:0",
          "modules" => %{"slot1" => "slot1"}
        })

      node = generate(sec_node(custom_properties: %{"systems" => systems}))
      module = generate(sec_module(sec_node_id: node.uuid, name: "channel1"))
      value = generate(parameter(name: "value", module_id: module.id))
      _status = generate(parameter(name: "status", module_id: module.id))

      row = Storage.to_row(4.2, value, ~U[2026-03-02 10:00:00Z], %{})
      %Ash.BulkResult{status: :success} = SecNodes.insert_readings([row])
      record_span!(node, ~U[2026-03-02 09:00:00Z], ~U[2026-03-02 12:00:00Z])
      node
    end

    test "absent parts follow the same rules", ctx do
      node = recording()
      {:ok, view, _html} = live(ctx.conn, ~p"/browse/node/#{node.uuid}/systems/slot1")
      render_async(view, 2_000)

      assert has_element?(view, "#slot-body g.sv-part[data-part=missing]")
      assert has_element?(view, "#slot-body g.sv-part[data-part=absent]")
      assert has_element?(view, "#system-missing-parts[data-count='2']")
      assert has_element?(view, "#slot-stop[disabled]")
      refute has_element?(view, "#slot-body [data-offline]")
    end

    test "a slot without its potentiostat names the role", ctx do
      node = recording(%{"slot1" => %{"pressure" => "channel1"}})
      {:ok, view, _html} = live(ctx.conn, ~p"/browse/node/#{node.uuid}/systems/slot1")
      assert has_element?(view, "[data-role=potentiostat]", "this recording does not have")
    end

    test "a card opens the slot of the recording at the time shown", ctx do
      node = recording()
      at = "2026-03-02T10:30:00.000Z"

      {:ok, view, _html} =
        live(ctx.conn, ~p"/browse/node/#{node.uuid}/systems/hotel1?#{%{at: at}}")

      render_async(view, 2_000)

      {:ok, slot, _html} =
        view
        |> element("#open-slot1")
        |> render_click()
        |> follow_redirect(ctx.conn, ~p"/browse/node/#{node.uuid}/systems/slot1?#{%{at: at}}")

      render_async(slot, 2_000)
      assert has_element?(slot, "#slot-body", "4.2")
      assert has_element?(slot, ~s(#history-at [datetime="#{at}"], #history-at[datetime="#{at}"]))
    end
  end
end
