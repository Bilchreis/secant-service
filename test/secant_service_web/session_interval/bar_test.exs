defmodule SecantServiceWeb.SessionInterval.BarTest do
  @moduledoc "The session bar as the server renders it: its data for the hook and its parts."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias SecantServiceWeb.SessionInterval.Bar

  @m 60_000
  @h 60 * @m

  defp render_bar(range, interval, extra \\ []) do
    render_component(
      &Bar.bar/1,
      [id: "session-bar", mode: "history", range: range, interval: interval] ++ extra
    )
    |> LazyHTML.from_fragment()
  end

  defp attr(doc, selector, name),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name) |> List.first()

  defp ids(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute("id")

  @range %{start: 8 * @h, end: 17 * @h, gaps: [[12 * @h, 13 * @h]]}

  test "the session, its gaps and the interval go to the hook" do
    doc = render_bar(@range, {9 * @h, 10 * @h})

    assert attr(doc, "#session-bar", "phx-hook") =~ "SessionBar"
    assert attr(doc, "#session-bar", "data-mode") == "history"
    assert attr(doc, "#session-bar", "data-start") == to_string(8 * @h)
    assert attr(doc, "#session-bar", "data-end") == to_string(17 * @h)
    assert attr(doc, "#session-bar", "data-gaps") == Jason.encode!([[12 * @h, 13 * @h]])
    assert attr(doc, "#session-bar", "data-from") == to_string(9 * @h)
    assert attr(doc, "#session-bar", "data-to") == to_string(10 * @h)
    assert attr(doc, "#session-bar", "data-at") == nil
  end

  test "the whole session is sent as its start and end" do
    doc = render_bar(@range, nil)
    assert attr(doc, "#session-bar", "data-from") == to_string(8 * @h)
    assert attr(doc, "#session-bar", "data-to") == to_string(17 * @h)
  end

  test "pickers, track and brush" do
    doc = render_bar(@range, nil)

    assert attr(doc, "#session-bar-from", "type") == "datetime-local"
    assert attr(doc, "#session-bar-from", "step") == "1"
    assert attr(doc, "#session-bar-to", "type") == "datetime-local"
    assert ids(doc, "#session-bar-track") == ["session-bar-track"]
    assert ids(doc, "#session-bar-brush") == ["session-bar-brush"]
  end

  test "presets shorter than the session, and all" do
    assert ids(render_bar(@range, nil), "#session-bar-presets button") ==
             ~w(session-bar-preset-10m session-bar-preset-1h session-bar-preset-6h session-bar-preset-all)

    short = %{start: 0, end: 47 * @m, gaps: []}

    assert ids(render_bar(short, nil), "#session-bar-presets button") ==
             ~w(session-bar-preset-10m session-bar-preset-all)

    long = %{start: 0, end: 21 * 24 * @h, gaps: []}
    assert "session-bar-preset-1d" in ids(render_bar(long, nil), "#session-bar-presets button")
  end

  test "a system view's bar carries the chosen time and a cursor" do
    doc = render_bar(@range, nil, mode: "system", at: 10 * @h)
    assert attr(doc, "#session-bar", "data-mode") == "system"
    assert attr(doc, "#session-bar", "data-at") == to_string(10 * @h)
    assert doc |> LazyHTML.query("[data-role=cursor]") |> Enum.count() == 1

    refute render_bar(@range, nil) |> LazyHTML.query("[data-role=cursor]") |> Enum.any?()
  end
end
