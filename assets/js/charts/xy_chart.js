import * as echarts from "echarts";
import { ThemeWatch, formatAxisNumber, isDarkTheme } from "./common";
import { cutAt, followCursor } from "./follow.mjs";
import { xyColors } from "./palette.mjs";

// ECharts hook for sv_xy_plot (one quantity vs another, throttled to rAF).
const cssVar = (name, fallback) =>
  getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fallback;

const axisName = (name, unit) => (unit ? `${name} [${unit}]` : name);

export const XYChart = {
  mounted() {
    this.box = this.el.querySelector("[data-role=chart]");
    this.empty = this.el.querySelector("[data-role=empty]");
    // key -> {name, data: [[x, y], …]}; the keys count up in order of first
    // appearance and tell series apart whose names read the same
    this.series = new Map();
    this.chart = null;
    this._frame = null;
    // the next draw starts the view afresh (zoom, legend selection)
    this._fresh = true;

    const id = this.el.id;
    this.emptyText = this.empty.textContent;
    // `keep`: a reload of the same live plot, whose view stays as it is
    // a historical plot: the points of more times than the one shown, each
    // point [x, y, ms since the origin]
    this.recorded = null;
    // from the start: the time may move before the first points are here
    this._unfollow = followCursor(this, (at) => this._moveTo(at));
    this.handleEvent(`xy-data-${id}`, ({ series, keep, failed, recorded }) => {
      this.series = new Map();
      this._add(series || []);
      this._record(recorded);
      this.empty.textContent = failed ? "Could not load the readings" : this.emptyText;
      if (!keep) this._fresh = true;
      this._schedule();
    });
    // the points of a thinned run for one time, once the time stays there
    this.handleEvent(`xy-exact-${id}`, ({ at, series }) => {
      if (!this.recorded) return;
      this.recorded.exact = {
        at,
        series: new Map(series.map(({ k, name, points }) => [k, { name, data: points }])),
      };
      if (this.recorded.shown === at) this._showUntil(at);
    });
    this.handleEvent(`xy-add-${id}`, ({ series }) => {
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
    this._resize = new ResizeObserver(() => {
      if (!this.box.clientWidth) return;
      if (this.chart) this.chart.resize();
      if (this._undrawn) this._draw();
    });
    this._resize.observe(this.box);

    this._draw();
    this.pushEventTo(this.el, "xy-ready", {});
  },

  reconnected() {
    // the page may start over at another time than the one last followed
    this._wanted = undefined;
    // the server side starts over after a reconnect and waits for this
    this.pushEventTo(this.el, "xy-ready", {});
  },

  _record(recorded) {
    this.recorded = recorded ? { ...recorded, all: this.series } : null;
    if (!recorded) return;
    // `_wanted` stays: points on their way may hold it when these do not
    this._showUntil(this._holds(this._wanted) ? this._wanted : recorded.at);
  },

  _holds(at) {
    return !!this.recorded && at >= this.recorded.from && at <= this.recorded.to;
  },

  // Shows the points up to `at`. A time that these do not hold leaves the plot
  // as it is until the server has sent others, which it does by itself.
  _moveTo(at) {
    this._wanted = at;
    if (this._holds(at)) this._showUntil(at);
  },

  _showUntil(at) {
    const { exact } = this.recorded;
    this.recorded.shown = at;
    const shown = cutAt(this.recorded, at);
    const from = exact?.at === at ? `${at} ` : "";
    const key = from + shown.map(([k, , first, end]) => `${k}:${first}-${end}`).join();
    if (key === this.recorded.key) return;
    this.recorded.key = key;
    this.series = new Map(shown.map(([k, s, first, end]) => [k, { ...s, data: s.data.slice(first, end) }]));
    this._schedule();
  },

  destroyed() {
    this._unfollow && this._unfollow();
    if (this._frame) cancelAnimationFrame(this._frame);
    ThemeWatch.remove(this._onThemeChange);
    this._resize && this._resize.disconnect();
    this.chart && this.chart.dispose();
    this.chart = null;
  },

  _add(series) {
    series.forEach(({ k, name, points }) => {
      const s = this.series.get(k);
      if (s) {
        for (const p of points) s.data.push(p);
      } else {
        this.series.set(k, { name, data: points.slice() });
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
    // out of sight (a page of a system view): drawn once it has a size
    this._undrawn = !this.box.clientWidth;
    if (this._undrawn) return;
    const points = [...this.series.values()].reduce((n, s) => n + s.data.length, 0);
    this.empty.style.display = points > 0 ? "none" : "";
    if (!this.chart) {
      this.chart = echarts.init(this.box, isDarkTheme() ? "dark" : null, { renderer: "canvas" });
      this._zoom = [];
      this.chart.on("datazoom", () => (this._zoom = null));
    }
    // live points replace only the series: the zoom and the legend's
    // selection stay as the user left them
    const fresh = this._fresh;
    this._fresh = false;
    if (fresh) this._zoom = [];
    const option = this._option(this._zoomed());
    this.chart.setOption(option, { ...(fresh ? { notMerge: true } : { replaceMerge: ["series"] }), lazyUpdate: true });
  },

  // the value window of each zoomed axis: the inside zoom settles a window
  // in percent, which the next option (by value) would otherwise drop, and
  // which would drift as the data grows. Read once after each zoom: the chart
  // copies its whole option for it, every point included.
  _zoomed() {
    if (this._zoom) return this._zoom;
    const zooms = this.chart.getOption().dataZoom || [];
    this._zoom = zooms.map((z) =>
      z.start > 0 || z.end < 100 ? { startValue: z.startValue, endValue: z.endValue } : {},
    );
    return this._zoom;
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
    const colors = xyColors(this.series.keys());
    const named = [...this.series].map(([k, s]) => ({ k, ...s, color: colors.get(k) }));
    const legendNames = named.filter((s) => s.color).map((s) => s.name);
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
            show: true, // merged into a legend hidden before
            type: "scroll",
            top: 0,
            data: legendNames,
            textStyle: { color: muted },
            inactiveColor: dark ? "#6b6b70" : "#93a4af",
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
          backgroundColor: dark ? "#333336" : "#36505f",
          color: "#fafafa",
          fontSize: 11,
        },
        lineStyle: { color: muted, type: "dashed" },
        crossStyle: { color: muted },
      },
      series: named.map((s) => {
        const color = s.color || muted;
        return {
          id: `s${s.k}`,
          name: s.name,
          type: "line",
          data: s.data,
          showSymbol: false,
          symbolSize: 4,
          sampling: false,
          z: s.color ? 2 : 1,
          lineStyle: { width: s.color ? 1.5 : 1, color, opacity: s.color ? 1 : 0.35 },
          itemStyle: { color },
          emphasis: { focus: "series" },
        };
      }),
    };
  },
};
