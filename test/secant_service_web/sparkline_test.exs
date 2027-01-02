defmodule SecantServiceWeb.SparklineTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Phoenix.LiveView.Utils
  alias SecantServiceWeb.Components.Sparkline

  # a live trend that waits for the request `ref`
  defp trend(params, ref) do
    socket = %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, at: nil, loading: ref, params: params, client_ready: false}
    }

    fn update ->
      {:ok, socket} = Sparkline.update(%{loaded: update}, socket)
      socket.assigns
    end
  end

  test "the browser is told how long a time the trend shows" do
    param = %{id: 1, name: "value", datainfo: %{"type" => "double"}}
    html = render_component(Sparkline, id: "trend", value_param: param)
    assert html =~ ~s(data-window-ms="#{Sparkline.window_ms()}")
  end

  test "a live trend takes what the page loaded, the last reading included" do
    ref = make_ref()
    params = [{"value", %{id: 1, name: "value"}}, {"target", %{id: 2, name: "target"}}]
    loaded = trend(params, ref)
    points = for i <- 1..360, do: [i, rem(i, 3)]

    assert %{loading: nil, history: %{"value" => ^points, "target" => []}} =
             loaded.({ref, %{1 => points}})

    # a failed load: a trend of the readings that come from now on
    assert %{loading: nil, history: history} = loaded.({ref, nil})
    assert history == %{}
  end

  # a card that is left and opened again asks again, for the same parameters
  test "a live trend ignores the answer to an earlier request, also a failed one" do
    ref = make_ref()
    loaded = trend([{"value", %{id: 1, name: "value"}}], ref)

    for points <- [%{1 => [[1, 2.0]]}, nil] do
      assigns = loaded.({make_ref(), points})
      assert assigns.loading == ref
      refute is_map_key(assigns, :history)
    end
  end

  test "a live reading with an impossible timestamp is left out" do
    socket = %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, id: "trend", at: nil, series: ["value"]}
    }

    reports = [[1.0, %{t: 1.0e308}], [2.0, %{t: 1_700_000_000.0}]]
    {:ok, socket} = Sparkline.update(%{append: reports, series: "value"}, socket)

    assert [["spark-add-trend", %{p: [[1_700_000_000_000, 2.0]]}]] =
             Utils.get_push_events(socket)
  end

  test "limits come from datainfo; placeholder bounds are dropped" do
    assert Sparkline.limits(%{"type" => "double", "min" => 0.0, "max" => 200.0}) == {0.0, 200.0}
    assert Sparkline.limits(%{"type" => "double", "min" => 0}) == {0, nil}
    assert Sparkline.limits(%{"type" => "double"}) == {nil, nil}

    assert Sparkline.limits(%{"type" => "int", "min" => -2_147_483_648, "max" => 2_147_483_647}) ==
             {nil, nil}

    assert Sparkline.limits(%{"type" => "double", "min" => -1.0e308, "max" => 1.0e308}) ==
             {nil, nil}
  end
end
