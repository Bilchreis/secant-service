defmodule SecantServiceWeb.DataBrowserLiveTest do
  @moduledoc "The data browser: tabs, descriptions, favourite, trash and restore."
  use SecantServiceWeb.ConnCase, async: true

  alias SecantService.SecNodes

  defp archived_node do
    generate(sec_node())
    |> SecNodes.archive_sec_node!()
    |> Ash.update!(%{}, action: :finish_archiving)
  end

  test "the active tab lists active nodes only", %{conn: conn} do
    active = generate(sec_node())
    archived = archived_node()

    {:ok, view, _html} = live(conn, "/browse?state_filter=active&limit=100")

    assert has_element?(view, "#uuid-#{active.uuid}")
    refute has_element?(view, "#uuid-#{archived.uuid}")
  end

  test "cleanup states its rule, and start times are marked for the viewer's time zone",
       %{conn: conn} do
    node = generate(sec_node())
    {:ok, view, _html} = live(conn, "/browse?state_filter=all&limit=100")

    assert has_element?(
             view,
             ~s(#cleanup-old-nodes-btn[data-confirm*="older than 30 days"][data-confirm*="Starred recordings are kept"])
           )

    assert has_element?(view, ~s(time#started-#{node.uuid}[datetime][phx-hook]), "UTC")
  end

  test "the description tooltip keeps line breaks, or says there is none", %{conn: conn} do
    described = generate(sec_node(description: "Cryostat\nsecond line"))
    undescribed = generate(sec_node())

    {:ok, view, _html} = live(conn, "/browse?state_filter=active&limit=100")

    text = fn node ->
      view
      |> element("#description-#{node.uuid}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
    end

    # flush against the tags: whitespace-pre-line would show any other newline
    assert text.(described) == "Cryostat\nsecond line"
    assert text.(undescribed) == "No description available."
  end

  test "shows a node's describe message, unless the node is gone", %{conn: conn} do
    node = generate(sec_node(describe_message: %{"modules" => %{"cryo" => %{}}}))
    {:ok, view, _html} = live(conn, "/browse?state_filter=active&limit=100")

    view |> element("#json-btn-#{node.uuid}") |> render_click()
    assert has_element?(view, ~s(#json_modal[data-show="true"] pre), "cryo")

    Ash.destroy!(node)
    view |> element("#json-btn-#{node.uuid}") |> render_click()
    assert has_element?(view, "#flash-error", "Failed to load the description.")
  end

  test "favourite, trash and restore an archived node", %{conn: conn} do
    node = archived_node()
    {:ok, view, _html} = live(conn, "/browse?state_filter=archived&limit=100")

    view |> element("#fav-btn-#{node.uuid}") |> render_click()
    assert {:ok, %{favourite: true}} = SecNodes.get_sec_node(node.uuid)

    view |> element("#trash-btn-#{node.uuid}") |> render_click()
    assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(node.uuid)

    {:ok, view, _html} = live(conn, "/browse?state_filter=trashed&limit=100")
    view |> element("#restore-btn-#{node.uuid}") |> render_click()
    assert {:ok, %{state: :archived}} = SecNodes.get_sec_node(node.uuid)
  end

  test "a session that just ended is finished, and can be trashed", %{conn: conn} do
    node = generate(sec_node()) |> SecNodes.archive_sec_node!()

    {:ok, page, _html} = live(conn, "/browse/node/#{node.uuid}")
    assert has_element?(page, ".sc-chip", "Finished")

    {:ok, view, _html} = live(conn, "/browse?state_filter=archived&limit=100")
    assert has_element?(view, "tr:has(#view-node-#{node.uuid}) span", "Finished")

    view |> element("#trash-btn-#{node.uuid}") |> render_click()
    assert {:ok, %{state: :trashed}} = SecNodes.get_sec_node(node.uuid)
  end

  test "unknown UUID events do not crash the view", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/browse?state_filter=active&limit=100")
    missing = Ecto.UUID.generate()

    for event <- ~w(toggle_favourite trash_node restore_node open_json_modal) do
      assert is_binary(render_click(view, event, %{"uuid" => missing}))
    end
  end
end
