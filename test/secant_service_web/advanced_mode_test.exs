defmodule SecantServiceWeb.AdvancedModeTest do
  use SecantServiceWeb.ConnCase, async: true

  alias SecantServiceWeb.DashboardComponents

  describe "advanced_parameter?/1" do
    test "flags parameters with advanced SECoP visibility" do
      for vis <- ["advanced", "Advanced", "expert", "admin", "2", "3", " expert "] do
        assert DashboardComponents.advanced_parameter?(%{name: "some_param", visibility: vis})
      end
    end

    test "flags known calibration, PID, and polling parameters regardless of visibility" do
      for name <- [
            "pollinterval",
            "_value_uncalibrated",
            "_target_calibrated",
            "_forward_calib_coeff",
            "_P_value",
            "_I_value",
            "_D_value"
          ] do
        assert DashboardComponents.advanced_parameter?(%{name: name, visibility: nil})
      end
    end

    test "keeps standard scientist parameters visible by default" do
      for name <- ["value", "target", "status", "ramp", "setpoint"] do
        refute DashboardComponents.advanced_parameter?(%{name: name, visibility: nil})
        refute DashboardComponents.advanced_parameter?(%{name: name, visibility: "user"})
      end
    end
  end

  describe "advanced_command?/1" do
    test "flags commands with advanced visibility only" do
      assert DashboardComponents.advanced_command?(%{visibility: "expert"})
      assert DashboardComponents.advanced_command?(%{visibility: "advanced"})
      refute DashboardComponents.advanced_command?(%{visibility: "user"})
      refute DashboardComponents.advanced_command?(%{visibility: nil})
    end
  end

  describe "layout toggle and pre-paint script" do
    test "renders the Advanced toggle button and dev-mode bootstrap script", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)
      doc = LazyHTML.from_document(html)

      toggle = LazyHTML.query(doc, "#advanced-mode-toggle")
      assert Enum.count(toggle) == 1
      assert LazyHTML.attribute(toggle, "aria-pressed") == ["false"]
      assert html =~ "secant:dev-mode"
      assert html =~ "phx:toggle-dev"
    end
  end
end
