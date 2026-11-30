defmodule SecantServiceWeb.RuntimeSystemCardTest do
  @moduledoc """
  System definitions loaded from a directory at runtime reach the pages:
  the dashboard shows their cards, and open dashboard and data-browser pages
  showing a node with systems re-mount after a successful load, keeping node
  and module.
  """
  use SecantServiceWeb.ConnCase, async: false, node: true

  import ExUnit.CaptureIO

  alias SecantServiceWeb.RuntimeSystems
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.Systems.Loader

  @moduletag :tmp_dir
  @moduletag :capture_log

  @card ~s(#card-magcur_x[data-system="PowerSupply:0"] #rt-body-magcur_x)

  setup %{conn: conn, tmp_dir: dir} do
    for key <- [:systems, :disabled_systems] do
      previous = Application.fetch_env(:secant_service, key)
      Application.delete_env(:secant_service, key)

      on_exit(fn ->
        with {:ok, value} <- previous, do: Application.put_env(:secant_service, key, value)
      end)
    end

    RuntimeSystems.setup_cleanup()
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.node_services())

    definition =
      RuntimeSystems.definition(dir, system: "PowerSupply", role: "current", card: "first")

    start_supervised!({Loader, dir: dir, poll_ms: false})
    assert {:ok, _} = Loader.reload()

    node_id = unique_node_id()
    {:ok, conn: conn, node_id: node_id, dir: dir, definition: definition}
  end

  defp description(node_id, systems?) do
    raw =
      raw_description("eq-rt-#{elem(node_id, 1)}", %{
        "magcur_x" => ~w(value status),
        "plain" => ~w(value status)
      })

    if systems?,
      do: put_systems(raw, %{ps: %{system: "PowerSupply:0", modules: %{current: "magcur_x"}}}),
      else: raw
  end

  defp open(ctx, systems? \\ true, query \\ "") do
    connect_node(ctx.node_id, description(ctx.node_id, systems?))
    node_id = ctx.node_id
    assert_receive {:node_services_ready, ^node_id, _}, 5_000
    {:ok, view, _html} = live(ctx.conn, "/dashboard?node=#{topic(ctx.node_id)}" <> query)
    render_async(view)
    view
  end

  defp change_card(ctx, text) do
    %{definition: %{role: role, file: file}, dir: dir} = ctx

    RuntimeSystems.write(
      dir,
      Path.join(file, "role.ex"),
      RuntimeSystems.role_source(role, card: text)
    )
  end

  defp break(dir),
    do:
      RuntimeSystems.write(
        dir,
        "broken.ex",
        "defmodule RuntimeSystemsTest.Broken, do: def(f, do: nope)\n"
      )

  test "the dashboard shows a directory definition's card, and the generic one once removed",
       ctx do
    view = open(ctx)
    assert has_element?(view, @card, "first")

    File.rm_rf!(ctx.dir)
    File.mkdir_p!(ctx.dir)
    assert {:ok, _} = Loader.reload()

    {:ok, view, _html} = live(ctx.conn, "/dashboard?node=#{topic(ctx.node_id)}")
    render_async(view)
    assert has_element?(view, "#card-magcur_x")
    refute has_element?(view, "#card-magcur_x[data-system]")
  end

  describe "open pages follow a load" do
    test "a dashboard on a bound node re-mounts with its node and module", ctx do
      view = open(ctx, true, "&module=magcur_x")
      assert has_element?(view, @card, "first")

      change_card(ctx, "second")
      assert {:ok, _} = Loader.reload()

      {path, _flash} = assert_redirect(view, 1_000)
      assert path == "/dashboard?node=#{URI.encode_www_form(topic(ctx.node_id))}&module=magcur_x"

      {:ok, view, _html} = live(ctx.conn, path)
      render_async(view)
      assert has_element?(view, @card, "second")
    end

    test "a dashboard on a node without systems stays", ctx do
      view = open(ctx, false)
      change_card(ctx, "second")
      assert {:ok, _} = Loader.reload()

      render(view)
      refute_redirected(view)
    end

    test "a failed load leaves the page and its card", ctx do
      view = open(ctx)
      break(ctx.dir)
      {result, _} = with_io(:stderr, fn -> Loader.reload() end)
      assert {:error, _} = result

      assert has_element?(view, @card, "first")
      refute_redirected(view)
    end

    test "a generation the page already has does not navigate", ctx do
      view = open(ctx)
      send(view.pid, {:system_definitions, Systems.generation()})

      render(view)
      refute_redirected(view)
    end

    test "the node browser on a recorded node with systems re-mounts with its module", ctx do
      systems = %{"ps" => %{"system" => "PowerSupply:0", "modules" => %{"current" => "magcur_x"}}}

      node =
        generate(sec_node(equipment_id: "rt browse", custom_properties: %{"systems" => systems}))

      generate(
        sec_module(sec_node_id: node.uuid, name: "magcur_x", interface_classes: ["Readable"])
      )

      {:ok, view, _html} = live(ctx.conn, "/browse/node/#{node.uuid}?module=magcur_x")
      assert {:ok, _} = Loader.reload()

      assert {"/browse/node/" <> rest, _flash} = assert_redirect(view, 1_000)
      assert rest == "#{node.uuid}?module=magcur_x"
    end
  end
end
