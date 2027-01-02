import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/secant_service";
import topbar from "../vendor/topbar";

import { cardButton } from "./card_click.mjs";
import { EChartsChart } from "./charts/echarts_chart";
import { ArraySpark, Sparkline } from "./charts/sparkline";
import { XYChart } from "./charts/xy_chart";
import { CopyToClipboard } from "./copy_button.mjs";
import { systemPageHooks } from "./system_page";

let csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");

// Width of the module inspector, remembered per browser.
const INSPECTOR_KEY = "secant:inspector-width";
try {
  const saved = parseInt(localStorage.getItem(INSPECTOR_KEY), 10);
  if (saved > 0) {
    document.documentElement.style.setProperty("--inspector-w", `${saved}px`);
  }
} catch (_e) {
  // storage unavailable (private mode): keep the CSS default
}

let Hooks = {};

// Drag handle on the left edge of the inspector panel. The width is kept in a
// CSS variable on <html>, outside the LiveView DOM, so patches never reset it.
Hooks.ResizablePanel = {
  mounted() {
    const panel = this.el.parentElement;
    const setWidth = (w) =>
      document.documentElement.style.setProperty("--inspector-w", `${Math.max(0, Math.round(w))}px`);
    // the width that the panel's CSS limits made of the one asked for
    const keep = () => {
      const width = Math.round(panel.getBoundingClientRect().width);
      setWidth(width);
      try { localStorage.setItem(INSPECTOR_KEY, String(width)); } catch (_e) {}
    };

    this._onDown = (e) => {
      e.preventDefault();
      const startX = e.clientX;
      const startW = panel.getBoundingClientRect().width;
      this.el.setPointerCapture(e.pointerId);
      document.body.style.userSelect = "none";
      const move = (ev) => setWidth(startW + (startX - ev.clientX));
      const up = () => {
        this.el.removeEventListener("pointermove", move);
        this.el.removeEventListener("pointerup", up);
        this.el.removeEventListener("pointercancel", up);
        document.body.style.userSelect = "";
        keep();
      };
      this.el.addEventListener("pointermove", move);
      this.el.addEventListener("pointerup", up);
      this.el.addEventListener("pointercancel", up);
    };
    this._onDblClick = () => {
      document.documentElement.style.removeProperty("--inspector-w");
      try { localStorage.removeItem(INSPECTOR_KEY); } catch (_e) {}
    };
    this._onKey = (e) => {
      if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
      e.preventDefault();
      const step = e.shiftKey ? 80 : 20;
      const w = panel.getBoundingClientRect().width + (e.key === "ArrowLeft" ? step : -step);
      setWidth(w);
      keep();
    };
    this.el.addEventListener("pointerdown", this._onDown);
    this.el.addEventListener("dblclick", this._onDblClick);
    this.el.addEventListener("keydown", this._onKey);
  },
  destroyed() {
    this.el.removeEventListener("pointerdown", this._onDown);
    this.el.removeEventListener("dblclick", this._onDblClick);
    this.el.removeEventListener("keydown", this._onKey);
  },
};

Hooks.CopyToClipboard = CopyToClipboard;
Hooks.EChartsChart = EChartsChart;
Hooks.Sparkline = Sparkline;
Hooks.ArraySpark = ArraySpark;
Hooks.XYChart = XYChart;
Object.assign(Hooks, systemPageHooks);

// The buttons drawn in a system's picture take the space bar as real ones do;
// Enter they send to the server themselves (`sv_svg_state`).
document.addEventListener("keydown", (e) => {
  if (e.key !== " " || e.ctrlKey || e.metaKey || e.altKey || e.defaultPrevented) return;
  if (!e.target.matches?.("svg [role=button]")) return;
  e.preventDefault(); // the page must not scroll, also while the key is held
  if (e.repeat) return;
  e.target.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
});

window.addEventListener("phx:reveal-panel", (e) => {
  if (window.innerWidth >= 1024) return;
  const el = document.getElementById(e.detail.id);
  if (!el) return;
  const r = el.getBoundingClientRect();
  if (r.top < 0 || r.top > window.innerHeight * 0.5) el.scrollIntoView({ behavior: "smooth", block: "start" });
});

// the row that an address opens, further down a list than fits the window
window.addEventListener("phx:reveal-row", (e) => {
  const el = document.getElementById(e.detail.id);
  if (!el) return;
  const { top, bottom } = el.getBoundingClientRect();
  if (top < 0 || bottom > window.innerHeight) el.scrollIntoView({ block: "start" });
});

document.addEventListener("click", (e) => {
  if (e.defaultPrevented) return;
  cardButton(e.target, window.getSelection()?.type === "Range")?.click();
});

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: { ...Hooks, ...colocatedHooks },
});

topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" });
window.addEventListener("phx:page-loading-start", (_info) => topbar.show(300));
window.addEventListener("phx:page-loading-stop", (_info) => topbar.hide());

liveSocket.connect();
window.liveSocket = liveSocket;

if (process.env.NODE_ENV === "development") {
  window.addEventListener(
    "phx:live_reload:attached",
    ({ detail: reloader }) => {
      reloader.enableServerLogs();

      let keyDown;
      window.addEventListener("keydown", (e) => (keyDown = e.key));
      window.addEventListener("keyup", (e) => (keyDown = null));
      window.addEventListener(
        "click",
        (e) => {
          if (keyDown === "c") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtCaller(e.target);
          } else if (keyDown === "d") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtDef(e.target);
          }
        },
        true,
      );

      window.liveReloader = reloader;
    },
  );
}
