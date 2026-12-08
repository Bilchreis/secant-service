import * as echarts from "echarts";
import { CHART_PALETTE, ThemeWatch, escHtml, formatAxisNumber, isDarkTheme } from "./common";

// ---------------------------------------------------------------------------
// XYChart: one quantity against another (the sv_xy_plot widget of system
// views), one line per series. The server sends all points once a load is
// done (xy-data-<id>, replacing everything), then the new live points
// (xy-add-<id>, appended per series), and xy-reset-<id> when a new segment
// starts. Each series comes with its colour index `c` (0..11) and whether
// it is muted (older than the latest 12: drawn faint, not in the legend).
// Redraws are throttled to one per animation frame.
// ---------------------------------------------------------------------------

// the page palette, then four more that stay apart in both themes
const XY_PALETTE = [...CHART_PALETTE, "#06b6d4", "#f97316", "#6366f1", "#14b8a6"];

const cssVar = (name, fallback) =>
  getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fallback;

const axisName = (name, unit) => (unit ? `${name} [${unit}]` : name);

export const XYChart = {
  mounted() {
    const d = this.el.dataset;
    this.axes = {
      x: { name: d.xName || "x", unit: d.xUnit || "", log: d.xScale === "log" },
      y: { name: d.yName || "y", unit: d.yUnit || "", log: d.yScale === "log" },
    };
    this.box = this.el.querySelector("[data-role=chart]");
    this.empty = this.el.querySelector("[data-role=empty]");
    // name -> {c, muted, data: [[x, y], …]}, in order of first appearance
    this.series = new Map();
    this.chart = null;
    this._frame = null;

    const id = this.el.id;
    this.handleEvent(`xy-data-${id}`, ({ series }) => {
      this.series = new Map();
      this._add(series || []);
      this._schedule();
    });
    this.handleEvent(`xy-add-${id}`, ({ series, mute }) => {
      (mute || []).forEach((name) => {
        const s = this.series.get(name);
        if (s) s.muted = true;
      });
      this._add(series || []);
      this._schedule();
    });
    this.handleEvent(`xy-reset-${id}`, () => {
      this.series = new Map();
      this._schedule();
    });

    this._onThemeChange = () => {
      if (!this.chart) return;
      this.chart.dispose();
      this.chart = null;
      this._schedule();
    };
    ThemeWatch.add(this._onThemeChange);
    this._resize = new ResizeObserver(() => this.chart && this.chart.resize());
    this._resize.observe(this.box);

    this._draw();
    this.pushEventTo(this.el, "xy-ready", {});
  },

  reconnected() {
    // the server side starts over after a reconnect and waits for this
    this.pushEventTo(this.el, "xy-ready", {});
  },

  destroyed() {
    if (this._frame) cancelAnimationFrame(this._frame);
    ThemeWatch.remove(this._onThemeChange);
    this._resize && this._resize.disconnect();
    this.chart && this.chart.dispose();
    this.chart = null;
  },

  _add(series) {
    series.forEach(({ name, c, muted, points }) => {
      const s = this.series.get(name);
      if (s) {
        s.muted = muted;
        for (const p of points) s.data.push(p);
      } else {
        this.series.set(name, { c, muted, data: points.slice() });
      }
    });
  },

  _schedule() {
    if (this._frame) return;
    this._frame = requestAnimationFrame(() => {
      this._frame = null;
      this._draw();
    });
  },

  _draw() {
    const points = [...this.series.values()].reduce((n, s) => n + s.data.length, 0);
    this.empty.style.display = points > 0 ? "none" : "";
    if (!this.chart) this.chart = echarts.init(this.box, isDarkTheme() ? "dark" : null, { renderer: "canvas" });
    this.chart.setOption(this._option(), { notMerge: true, lazyUpdate: true });
  },

  _option() {
    const muted = cssVar("--sc-muted", "#888");
    const line = cssVar("--sc-line", "#ddd");
    const dark = isDarkTheme();
    const named = [...this.series.entries()];
    const legendNames = named.filter(([, s]) => !s.muted).map(([name]) => name);
    const showLegend = named.length > 1;
    const { x, y } = this.axes;

    const axis = (a, extra) => ({
      type: a.log ? "log" : "value",
      scale: true,
      name: axisName(a.name, a.unit),
      nameTextStyle: { color: muted },
      axisLabel: { color: muted, formatter: formatAxisNumber, hideOverlap: true },
      axisLine: { lineStyle: { color: line } },
      splitLine: { lineStyle: { color: line } },
      ...extra,
    });

    return {
      animation: false,
      backgroundColor: "transparent",
      textStyle: { fontFamily: "JetBrains Mono, ui-monospace, monospace", color: muted },
      grid: { left: 64, right: 24, top: showLegend ? 40 : 16, bottom: 48 },
      legend: showLegend
        ? {
            type: "scroll",
            top: 0,
            data: legendNames,
            textStyle: { color: muted },
            inactiveColor: dark ? "#6b6b70" : "#9a9aa0",
          }
        : { show: false },
      xAxis: axis(x, { nameLocation: "middle", nameGap: 28 }),
      yAxis: axis(y, { nameLocation: "middle", nameGap: 48 }),
      dataZoom: [
        { type: "inside", xAxisIndex: 0, filterMode: "none" },
        { type: "inside", yAxisIndex: 0, filterMode: "none", zoomOnMouseWheel: "shift" },
      ],
      tooltip: {
        trigger: "item",
        appendTo: "body",
        transitionDuration: 0,
        backgroundColor: dark ? "#1f1f22" : "#ffffff",
        borderColor: dark ? "#333336" : "#d4d4d8",
        textStyle: { fontSize: 11, color: dark ? "#e4e4e7" : "#27272a" },
        formatter: (p) => {
          const [vx, vy] = p.value || [];
          const head = showLegend ? `${escHtml(p.seriesName)}<br>` : "";
          return (
            head +
            `${escHtml(x.name)}: ${formatAxisNumber(vx)} ${escHtml(x.unit)}<br>` +
            `${escHtml(y.name)}: ${formatAxisNumber(vy)} ${escHtml(y.unit)}`
          );
        },
      },
      series: named.map(([name, s]) => {
        const color = s.muted ? muted : XY_PALETTE[s.c % XY_PALETTE.length];
        return {
          name,
          type: "line",
          data: s.data,
          showSymbol: false,
          symbolSize: 4,
          sampling: false,
          large: s.data.length > 5000,
          z: s.muted ? 1 : 2,
          lineStyle: { width: s.muted ? 1 : 1.5, color, opacity: s.muted ? 0.35 : 1 },
          itemStyle: { color },
          emphasis: { focus: "series" },
        };
      }),
    };
  },
};
