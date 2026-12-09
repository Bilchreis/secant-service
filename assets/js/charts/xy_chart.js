import * as echarts from "echarts";
import { CHART_PALETTE, ThemeWatch, formatAxisNumber, isDarkTheme } from "./common";

// ---------------------------------------------------------------------------
// XYChart: one quantity against another (the sv_xy_plot widget of system
// views), one line per series. The server sends all points once a load is
// done (xy-data-<id>, replacing everything), then the new live points
// (xy-add-<id>, appended per series), and xy-reset-<id> when a new segment
// starts. A live plot loads again as it grows or its window moves on; that
// xy-data comes with `keep`. Each series comes with its colour index `c`
// (0..11) and whether it is muted (older than the latest 12: drawn faint,
// not in the legend).
// Redraws are throttled to one per animation frame. New live points keep
// the zoomed window (by value) and the series hidden in the legend, and so
// does a reload; other new data or a reset does not.
// ---------------------------------------------------------------------------

// the page palette without its grey (too close to the muted colour), then
// five more that stay apart in both themes: twelve colours
const XY_PALETTE = [
  ...CHART_PALETTE.filter((c) => c !== "#a3a3a8"),
  "#06b6d4",
  "#f97316",
  "#6366f1",
  "#14b8a6",
  "#b45309",
];

const cssVar = (name, fallback) =>
  getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fallback;

const axisName = (name, unit) => (unit ? `${name} [${unit}]` : name);

export const XYChart = {
  mounted() {
    this.box = this.el.querySelector("[data-role=chart]");
    this.empty = this.el.querySelector("[data-role=empty]");
    // key -> {name, c, muted, data: [[x, y], …]}, in order of first
    // appearance; the key `k` tells series apart whose names read the same
    this.series = new Map();
    this.chart = null;
    this._frame = null;
    // the next draw starts the view afresh (zoom, legend selection)
    this._fresh = true;

    const id = this.el.id;
    this.emptyText = this.empty.textContent;
    // `keep`: a reload of the same live plot, whose view stays as it is
    this.handleEvent(`xy-data-${id}`, ({ series, keep, failed }) => {
      this.series = new Map();
      this._add(series || []);
      this.empty.textContent = failed ? "Could not load the readings" : this.emptyText;
      if (!keep) this._fresh = true;
      this._schedule();
    });
    this.handleEvent(`xy-add-${id}`, ({ series, mute }) => {
      (mute || []).forEach((k) => {
        const s = this.series.get(k);
        if (s) s.muted = true;
      });
      this._add(series || []);
      this._schedule();
    });
    this.handleEvent(`xy-reset-${id}`, () => {
      this.series = new Map();
      this._fresh = true;
      this._schedule();
    });

    this._onThemeChange = () => {
      if (!this.chart) return;
      this.chart.dispose();
      this.chart = null;
      this._fresh = true;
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
    series.forEach(({ k, name, c, muted, points }) => {
      const s = this.series.get(k);
      if (s) {
        s.muted = muted;
        for (const p of points) s.data.push(p);
      } else {
        this.series.set(k, { name, c, muted, data: points.slice() });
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
    // live points replace only the series: the zoom and the legend's
    // selection stay as the user left them
    const fresh = this._fresh;
    this._fresh = false;
    const option = this._option(fresh ? null : this._zoomed());
    this.chart.setOption(option, { ...(fresh ? { notMerge: true } : { replaceMerge: ["series"] }), lazyUpdate: true });
  },

  // the value window of each zoomed axis: the inside zoom settles a window
  // in percent, which the next option (by value) would otherwise drop, and
  // which would drift as the data grows
  _zoomed() {
    const zooms = (this.chart && this.chart.getOption().dataZoom) || [];
    return zooms.map((z) =>
      z.start > 0 || z.end < 100 ? { startValue: z.startValue, endValue: z.endValue } : {},
    );
  },

  // read on each draw: the attributes follow the server's names and units
  _axes() {
    const d = this.el.dataset;
    return {
      x: { name: d.xName || "x", unit: d.xUnit || "", log: d.xScale === "log" },
      y: { name: d.yName || "y", unit: d.yUnit || "", log: d.yScale === "log" },
    };
  },

  // `zoom`: per dataZoom, the value window to keep (none on a fresh view)
  _option(zoom) {
    const muted = cssVar("--sc-muted", "#888");
    const line = cssVar("--sc-line", "#ddd");
    const dark = isDarkTheme();
    const named = [...this.series.entries()];
    const legendNames = named.filter(([, s]) => !s.muted).map(([, s]) => s.name);
    const showLegend = named.length > 1;
    const { x, y } = this._axes();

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
      // zoomed by value, so a zoomed view stays put while live points come
      dataZoom: [
        { type: "inside", xAxisIndex: 0, filterMode: "none", rangeMode: ["value", "value"] },
        {
          type: "inside",
          yAxisIndex: 0,
          filterMode: "none",
          zoomOnMouseWheel: "shift",
          rangeMode: ["value", "value"],
        },
      ].map((z, i) => ({ ...z, ...((zoom && zoom[i]) || {}) })),
      // a crosshair whose axis labels read x and y under the cursor: the
      // lines draw no symbols, so there is no point to show a tooltip for
      tooltip: { trigger: "none", axisPointer: { type: "cross" } },
      axisPointer: {
        label: {
          formatter: ({ value }) => formatAxisNumber(value),
          backgroundColor: dark ? "#333336" : "#52525b",
          color: "#fafafa",
          fontSize: 11,
        },
        lineStyle: { color: muted, type: "dashed" },
        crossStyle: { color: muted },
      },
      series: named.map(([k, s]) => {
        const color = s.muted ? muted : XY_PALETTE[s.c % XY_PALETTE.length];
        return {
          id: `s${k}`,
          name: s.name,
          type: "line",
          data: s.data,
          showSymbol: false,
          symbolSize: 4,
          sampling: false,
          z: s.muted ? 1 : 2,
          lineStyle: { width: s.muted ? 1 : 1.5, color, opacity: s.muted ? 0.35 : 1 },
          itemStyle: { color },
          emphasis: { focus: "series" },
        };
      }),
    };
  },
};
