defmodule SecantServiceWeb.SparklineTest do
  use ExUnit.Case, async: true

  alias SecantServiceWeb.Components.Sparkline

  defp trend(params) do
    socket = %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, at: nil, loading: true, params: params, client_ready: false}
    }

    fn update ->
      {:ok, socket} = Sparkline.update(%{loaded: update}, socket)
      socket.assigns
    end
  end

  test "a live trend takes what the page loaded, the last reading included" do
    loaded = trend([{"value", %{id: 1, name: "value"}}, {"target", %{id: 2, name: "target"}}])
    wanted = [%{id: 1, held: false}, %{id: 2, held: true}]
    points = for i <- 1..360, do: [i, rem(i, 3)]

    assert %{loading: false, history: %{"value" => ^points, "target" => []}} =
             loaded.({wanted, %{1 => points}})

    # a failed load: a trend of the readings that come from now on
    assert %{loading: false, history: history} = loaded.({wanted, nil})
    assert history == %{}
  end

  test "a live trend ignores what was loaded for other parameters" do
    loaded = trend([{"value", %{id: 1, name: "value"}}])
    assignments = loaded.({[%{id: 7, held: false}], %{7 => [[1, 2.0]]}})

    assert assignments.loading
    refute is_map_key(assignments, :history)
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
