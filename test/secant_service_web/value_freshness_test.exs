defmodule SecantServiceWeb.ValueFreshnessTest do
  use ExUnit.Case, async: true

  alias SecantServiceWeb.Components.ValueFreshness, as: ValueFreshnessComponent
  alias SecantServiceWeb.ValueFreshness
  import Phoenix.LiveViewTest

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

  describe "format_e/2" do
    test "formats numeric e with unit and non-numeric e safely" do
      assert ValueFreshness.format_e(0.05, %{"type" => "double", "unit" => "K"}) == "± 0.05 K"
      assert ValueFreshness.format_e(0.05, %{"type" => "double"}) == "± 0.05"
      assert ValueFreshness.format_e([0.1, 0.2], nil) == "± [0.1,0.2]"
      assert ValueFreshness.format_e(nil, %{"unit" => "K"}) == nil
    end
  end

  describe "ValueFreshness components" do
    test "gives a live read-only value what the browser needs for its age, stale mark and tooltip" do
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
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~s(id="vf-1")
      assert html =~ ~s(data-ts-ms="1700000020000")
      assert html =~ ~s(data-threshold-ms="60000")
      assert html =~ ~s(data-readonly="true")
      assert html =~ ~s(phx-hook="SecantServiceWeb.Components.ValueFreshness.ValueFreshness")
      assert html =~ ~s(data-ts-source="t")
      assert html =~ ~s(data-e="± 0.05 K")
      assert html =~ ~s(tabindex="0")
      assert html =~ "sc-freshness-focusable"
      # the browser's to say, and no room for it missing before it does
      refute html =~ "data-value-stale"
      refute html =~ "title="
      assert html =~ ~r/<span[^>]*data-freshness-age[^>]*empty:hidden[^>]*><\/span>/
      assert html =~ "min-h-4"
      assert html =~ "sc-adv"
      assert html =~ "± 0.05 K"
      assert html =~ "14.11.2023 22:13:40 UTC"
    end

    test "an age beside the value takes no space while there is none" do
      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-inline",
          freshness: ValueFreshness.extract(%{t: 1_700_000_090.0}, nil),
          readonly: true,
          threshold_ms: 20_000,
          show_age: true,
          inline: true,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~r/<span[^>]*data-freshness-age[^>]*empty:hidden[^>]*><\/span>/
    end

    test "a value with nothing to tell takes no focus" do
      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-none",
          freshness: ValueFreshness.extract(nil),
          show_age: true,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "–" end}]
        )

      refute html =~ "tabindex"
      refute html =~ "data-freshness-age"
      assert html =~ "min-h-4"
    end

    test "historical wrapper omits live staleness and inline age while exposing recorded timestamp" do
      freshness = ValueFreshness.extract(%{t: 1_700_000_000.0}, nil)

      html =
        render_component(&ValueFreshnessComponent.freshness_wrap/1,
          id: "vf-hist",
          freshness: freshness,
          readonly: true,
          mode: :historical,
          threshold_ms: 60_000,
          show_age: true,
          show_dev: true,
          inline: true,
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "25.0 K" end}]
        )

      assert html =~ ~s(data-mode="historical")
      refute html =~ "data-threshold-ms"
      refute html =~ "data-readonly"
      refute html =~ "data-freshness-age"
      assert html =~ "14.11.2023 22:13:20 UTC"
    end
  end
end
