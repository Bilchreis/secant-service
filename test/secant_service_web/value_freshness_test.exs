defmodule SecantServiceWeb.ValueFreshnessTest do
  use ExUnit.Case, async: true

  alias SecantServiceWeb.Components.ValueFreshness, as: ValueFreshnessComponent
  alias SecantServiceWeb.ValueFreshness
  import Phoenix.LiveViewTest

  @now_ms 1_700_000_100_000

  describe "extract/1 and extract/2" do
    test "extracts numeric t (atom or string key) and e from a data_report" do
      processed = %{
        data_report: [25.0, %{t: 1_700_000_097.25, e: 0.05}],
        received_at: 1_700_000_099_000
      }

      assert %{
               ts_ms: 1_700_000_097_250,
               source: :t,
               e: 0.05,
               qualifiers: %{t: 1_700_000_097.25, e: 0.05}
             } = ValueFreshness.extract(processed)

      string_keyed = %{
        data_report: [25.0, %{"t" => 1_700_000_097, "e" => 0.1}],
        received_at: 1_700_000_099_000
      }

      assert %{ts_ms: 1_700_000_097_000, source: :t, e: 0.1} =
               ValueFreshness.extract(string_keyed)
    end

    test "falls back to received_at without forging a t qualifier when t is missing" do
      processed = %{data_report: [25.0, %{}], received_at: 1_700_000_095_000}

      freshness = ValueFreshness.extract(processed)

      assert freshness.ts_ms == 1_700_000_095_000
      assert freshness.source == :received_at
      assert freshness.qualifiers == %{}
      refute Map.has_key?(freshness.qualifiers, :t)
      refute Map.has_key?(freshness.qualifiers, "t")
    end

    test "falls back to received_at when t is no possible date" do
      processed = %{data_report: [25.0, %{t: 1.0e308}], received_at: 1_700_000_095_000}

      assert %{ts_ms: 1_700_000_095_000, source: :received_at} =
               ValueFreshness.extract(processed)
    end

    test "prefers error_report qualifiers when an error arrived after data_report" do
      processed = %{
        data_report: [25.0, %{t: 1_700_000_050.0}],
        error_report: ["HardwareError", "unplugged", %{t: 1_700_000_098.0}],
        received_at: 1_700_000_099_000
      }

      assert %{ts_ms: 1_700_000_098_000, source: :t} = ValueFreshness.extract(processed)
    end

    test "handles nil and missing reports cleanly" do
      assert %{ts_ms: nil, source: nil, e: nil, qualifiers: %{}} = ValueFreshness.extract(nil)
      assert %{ts_ms: nil, source: nil, e: nil, qualifiers: %{}} = ValueFreshness.extract(%{})
    end
  end

  describe "pollinterval_ms/1 and threshold_ms/1" do
    test "uses 10x positive pollinterval and falls back to 60 s otherwise" do
      assert ValueFreshness.pollinterval_ms(%{data_report: [2.5, %{}]}) == 2_500
      assert ValueFreshness.threshold_ms(2_500) == 25_000

      assert ValueFreshness.pollinterval_ms(%{data_report: [0, %{}]}) == nil
      assert ValueFreshness.pollinterval_ms(%{data_report: [-1.0, %{}]}) == nil
      assert ValueFreshness.pollinterval_ms(%{error_report: ["Err", "msg"]}) == nil
      assert ValueFreshness.pollinterval_ms(nil) == nil

      assert ValueFreshness.threshold_ms(nil) == 60_000
      assert ValueFreshness.threshold_ms(0) == 60_000
    end
  end

  describe "show_age?/3" do
    test "shows inline age only strictly past the staleness threshold" do
      refute ValueFreshness.show_age?(@now_ms - 20_000, 20_000, @now_ms)
      assert ValueFreshness.show_age?(@now_ms - 20_001, 20_000, @now_ms)
      refute ValueFreshness.show_age?(nil, 20_000, @now_ms)
    end
  end

  describe "stale?/4" do
    test "marks read-only values stale only strictly past threshold" do
      threshold = 20_000

      refute ValueFreshness.stale?(@now_ms - 19_999, threshold, true, @now_ms)
      refute ValueFreshness.stale?(@now_ms - 20_000, threshold, true, @now_ms)
      assert ValueFreshness.stale?(@now_ms - 20_001, threshold, true, @now_ms)
    end

    test "never marks writable values or missing timestamps stale" do
      refute ValueFreshness.stale?(@now_ms - 7_200_000, 60_000, false, @now_ms)
      refute ValueFreshness.stale?(nil, 60_000, true, @now_ms)
    end
  end

  describe "format_age/2" do
    test "formats seconds, minutes, hours, and days and clamps negative skew at 0 s" do
      assert ValueFreshness.format_age(@now_ms + 5_000, @now_ms) == "updated 0 s ago"
      assert ValueFreshness.format_age(@now_ms - 3_400, @now_ms) == "updated 3 s ago"
      assert ValueFreshness.format_age(@now_ms - 125_000, @now_ms) == "updated 2 min ago"
      assert ValueFreshness.format_age(@now_ms - 7_200_000, @now_ms) == "updated 2 h ago"
      assert ValueFreshness.format_age(@now_ms - 172_800_000, @now_ms) == "updated 2 d ago"
      assert ValueFreshness.format_age(nil, @now_ms) == nil
    end
  end

  describe "format_utc/1, format_e/2, and tooltip_text/3" do
    test "formats UTC fallback matching LocalTime precision" do
      assert ValueFreshness.format_utc(1_700_000_100_000) == "14.11.2023 22:15:00 UTC"
      assert ValueFreshness.format_utc(nil) == nil
    end

    test "formats numeric e with unit and non-numeric e safely" do
      assert ValueFreshness.format_e(0.05, %{"type" => "double", "unit" => "K"}) == "± 0.05 K"
      assert ValueFreshness.format_e(0.05, %{"type" => "double"}) == "± 0.05"
      assert ValueFreshness.format_e([0.1, 0.2], nil) == "± [0.1,0.2]"
      assert ValueFreshness.format_e(nil, %{"unit" => "K"}) == nil
    end

    test "builds live and historical tooltips with base text, received marker, and e" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_097.0, e: 0.02}, nil)

      assert ValueFreshness.tooltip_text(freshness, %{"unit" => "K"},
               mode: :live,
               now_ms: @now_ms
             ) == "updated 3 s ago · 14.11.2023 22:14:57 UTC · ± 0.02 K"

      assert ValueFreshness.tooltip_text(freshness, %{"unit" => "K"},
               mode: :historical,
               now_ms: @now_ms
             ) == "14.11.2023 22:14:57 UTC · ± 0.02 K"

      rx_only = ValueFreshness.extract(%{}, 1_700_000_095_000)

      assert ValueFreshness.tooltip_text(rx_only, nil,
               base: "ramping",
               mode: :live,
               now_ms: @now_ms
             ) == "ramping · updated 5 s ago · 14.11.2023 22:14:55 UTC (received)"
    end
  end

  describe "ValueFreshness components" do
    test "renders live stale read-only wrapper with inline age, dev detail seam, and focus tooltip" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_020.0, e: 0.05}, nil)

      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-1",
          freshness: freshness,
          datainfo: %{"type" => "double", "unit" => "K"},
          readonly: true,
          threshold_ms: 60_000,
          mode: :live,
          show_age: true,
          show_dev: true,
          now_ms: @now_ms,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~s(id="vf-1")
      assert html =~ ~s(data-value-stale="true")
      assert html =~ ~s(data-ts-ms="1700000020000")
      assert html =~ ~s(data-threshold-ms="60000")
      assert html =~ ~s(data-readonly="true")
      assert html =~ ~s(phx-hook="SecantServiceWeb.Components.ValueFreshness.ValueFreshness")
      assert html =~ "updated 1 min ago"
      assert html =~ "tabular-nums"
      assert html =~ "min-h-4"
      assert html =~ "sc-adv"
      assert html =~ "± 0.05 K"
      assert html =~ "14.11.2023 22:13:40 UTC"
    end

    test "hides inline age while below staleness threshold while keeping reserved line height and hover tooltip" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_090.0}, nil)

      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-fresh",
          freshness: freshness,
          readonly: true,
          threshold_ms: 20_000,
          mode: :live,
          show_age: true,
          show_dev: true,
          now_ms: @now_ms,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~s(data-threshold-ms="20000")
      assert html =~ ~s(data-value-stale="false")
      assert html =~ ~r/<span[^>]*data-freshness-age[^>]*class="[^"]*hidden[^"]*"/
      assert html =~ "min-h-4"
      assert html =~ "updated 10 s ago"
    end

    test "historical wrapper omits live staleness and inline age while exposing recorded timestamp" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_000.0}, nil)

      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-hist",
          freshness: freshness,
          readonly: true,
          mode: :historical,
          show_age: true,
          inline: true,
          now_ms: @now_ms,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~s(data-mode="historical")
      refute html =~ "data-value-stale"
      refute html =~ "data-freshness-age"
      assert html =~ "14.11.2023 22:13:20 UTC"
    end

    test "freshness_svg_text renders SVG title and stale attribute in live mode" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_010.0, e: 0.1}, nil)

      html =
        render_component(&ValueFreshnessComponent.freshness_svg_text/1,
          id: "vf-svg",
          freshness: freshness,
          datainfo: %{"type" => "double", "unit" => "mbar"},
          readonly: true,
          threshold_ms: 60_000,
          mode: :live,
          now_ms: @now_ms,
          x: "10",
          y: "20",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "1.2 mbar" end}]
        )

      assert html =~ "<text"
      assert html =~ ~s(phx-hook="SecantServiceWeb.Components.ValueFreshness.ValueFreshness")
      assert html =~ ~s(data-value-stale="true")
      assert html =~ "<title data-freshness-title>"
      assert html =~ "± 0.1 mbar"
    end
  end
end
