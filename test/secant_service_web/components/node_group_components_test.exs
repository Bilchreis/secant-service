defmodule SecantServiceWeb.NodeGroupComponentsTest do
  @moduledoc "The list of a group's nodes: headings, order and what is said about each."
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import SecantServiceWeb.NodeGroupComponents

  @at ~U[2026-01-01 14:32:00Z]

  defp member(address, fields),
    do: Map.merge(%{address: address, online?: false, disconnected_at: nil}, Map.new(fields))

  defp online(address, fields \\ []),
    do: member(address, [online?: true, state: :initialized, active: true] ++ fields)

  defp list(members, current \\ nil) do
    assigns = %{members: members, current: current}

    ~H"""
    <.member_list members={@members} current={@current}>
      <:item :let={member}>
        <a href={"/" <> member.address}>
          <.member_label id={"since-" <> member.address} member={member} current={@current} />
        </a>
      </:item>
      <:action :let={member}><button :if={not member.online?}>close</button></:action>
    </.member_list>
    """
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  defp text(doc, selector) do
    doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.replace(~r/\s+/, " ")
  end

  defp entry(doc, address), do: text(doc, "li[data-address='#{address}']")

  test "lists the members in the order given, under a heading each" do
    d = list([online("h:2"), member("h:1", state: :disconnected, disconnected_at: @at)])

    assert d |> LazyHTML.query("li") |> LazyHTML.attribute("data-address") == ["h:2", "h:1"]
    assert text(d, "h3") =~ ~r/Online 1.*Disconnected 1/
    # the slots
    assert d |> LazyHTML.query("li a") |> LazyHTML.attribute("href") == ["/h:2", "/h:1"]
    assert d |> LazyHTML.query("li button") |> Enum.count() == 1
  end

  test "leaves out the heading of an empty part" do
    refute text(list([online("h:1")]), "h3") =~ "Disconnected"
  end

  test "says how each node is connected" do
    d =
      list([
        online("h:1"),
        online("h:2", active: false),
        member("h:3", state: :disconnected, disconnected_at: @at),
        member("h:4", state: :disconnected),
        # their connection is open: an earlier disconnect says nothing
        member("h:5", state: :could_not_initialize, disconnected_at: @at),
        member("h:6", state: :connected, disconnected_at: @at),
        member("h:7", [])
      ])

    assert entry(d, "h:1") =~ "connected"
    assert entry(d, "h:2") =~ "live updates paused"
    assert entry(d, "h:3") =~ "disconnected since 01.01.2026 14:32 UTC"
    assert entry(d, "h:4") =~ "never connected"
    assert entry(d, "h:5") =~ "not answering"
    assert entry(d, "h:6") =~ "connecting"
    assert entry(d, "h:7") =~ "not connected"

    assert d |> LazyHTML.query("time") |> LazyHTML.attribute("id") == ["since-h:3"]
  end

  test "marks the node on screen" do
    d = list([online("h:1"), online("h:2")], "h:2")
    assert d |> LazyHTML.query("li[data-address='h:2'] [data-on-screen]") |> Enum.count() == 1
    assert d |> LazyHTML.query("[data-on-screen]") |> Enum.count() == 1
  end
end
