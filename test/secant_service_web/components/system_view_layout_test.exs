defmodule SecantServiceWeb.SystemViewLayoutTest do
  @moduledoc """
  The markup of the layout components of system views. What the service makes of
  it on a page is up to the CSS and `assets/js/fit_page.mjs`.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import SecantServiceWeb.SystemView.Layout

  defp doc(template), do: template |> rendered_to_string() |> LazyHTML.from_fragment()
  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()
  defp text(doc, selector), do: doc |> LazyHTML.query(selector) |> LazyHTML.text()
  defp attrs(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  test "panels, alone and on top of each other, are children of the grid" do
    assigns = %{}

    doc =
      doc(~H"""
      <.sv_grid min="20rem" id="grid">
        <.sv_panel title="Heating" class="wide" data-panel>plot</.sv_panel>
        <.sv_stack id="stack">
          <.sv_panel title="Inlet">a</.sv_panel>
          <.sv_panel title="Outlet">b</.sv_panel>
        </.sv_stack>
      </.sv_grid>
      """)

    assert count(doc, "#grid.sv-grid > section.sv-panel.wide[data-panel]") == 1
    assert count(doc, "#grid > #stack.sv-stack > .sv-panel") == 2
    assert text(doc, "#grid > .sv-panel > .sv-panel-body") =~ "plot"
    assert attrs(doc, "#grid", "style") == ["--sv-grid-min: 20rem;"]
  end

  test "the actions of a panel are beside its title, outside of its content" do
    assigns = %{}

    doc =
      doc(~H"""
      <.sv_panel title="Heating" subtitle="of the cell">
        <:actions><button>Stop</button></:actions>
        plot
      </.sv_panel>
      """)

    assert text(doc, "h3") == "Heating"
    assert text(doc, "h3 + p") == "of the cell"
    assert count(doc, ".sv-panel > div:first-child button") == 1
    assert count(doc, ".sv-panel-body button") == 0
  end

  test "what scrolls has a greatest height, with a label a name and the keyboard, and own styles are kept" do
    assigns = %{}

    doc =
      doc(~H"""
      <.sv_scroll id="plain">a</.sv_scroll>
      <.sv_scroll id="named" height="16rem" label="Concentrations" divided>b</.sv_scroll>
      <.sv_scroll id="thin" style="scrollbar-width: thin">c</.sv_scroll>
      <.sv_grid id="wide" style="gap: 2rem">d</.sv_grid>
      """)

    assert attrs(doc, "#plain", "style") == ["--sv-scroll-h: 24rem;"]
    assert attrs(doc, "#thin", "style") == ["--sv-scroll-h: 24rem;scrollbar-width: thin"]
    assert attrs(doc, "#wide", "style") == ["--sv-grid-min: 26rem;gap: 2rem"]
    assert count(doc, "#plain[tabindex], #plain[role], #plain[aria-label]") == 0
    assert attrs(doc, "#named", "style") == ["--sv-scroll-h: 16rem;"]

    assert count(
             doc,
             ~s(#named.sv-scroll-divided[role=region][tabindex="0"][aria-label=Concentrations])
           ) == 1
  end
end
