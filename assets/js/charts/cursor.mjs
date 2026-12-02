// The time cursor of a historical system view on its plots: a line at the
// chosen time, and a time window that follows it.
// Methods of the EChartsChart hook (see ./echarts_chart.js); the pure parts
// are exported for tests (./cursor.test.mjs).

// the series that draw the cursor line, one per time axis
export const CURSOR = "time-cursor";

// how much time a following plot shows until it is zoomed to another width
export const FOLLOW_MS = 20 * 60 * 1000;

// The window [from, to] of `width` ms centred on `at`, shifted to stay
// inside `full` ([first, last] of the plot). null when the plot shows all
// of `full` anyway: it is no wider than `width`.
export function followWindow(at, width, full) {
  if (!full || !Number.isFinite(at) || !(width > 0)) return null;
  const [lo, hi] = full;
  if (hi - lo <= width) return null;
  let from = at - width / 2;
  from = Math.min(Math.max(from, lo), hi - width);
  return [from, from + width];
}

// One cursor series per time axis of `option` (the grids of a struct plot
// each have their own), on the first value axis of that axis's grid, with a
// line at `at` (none while it is null).
export function cursorSeries(option, at, style) {
  const xAxes = Array.isArray(option.xAxis) ? option.xAxis : [option.xAxis || {}];
  const yAxes = Array.isArray(option.yAxis) ? option.yAxis : [option.yAxis || {}];
  return xAxes.map((x, i) => {
    const grid = (x && x.gridIndex) || 0;
    const y = yAxes.findIndex((ax) => ((ax && ax.gridIndex) || 0) === grid);
    return {
      id: `${CURSOR}-${i}`,
      type: "line",
      data: [],
      silent: true,
      animation: false,
      xAxisIndex: i,
      yAxisIndex: y < 0 ? 0 : y,
      markLine: {
        silent: true,
        z: 10,
        animation: false,
        symbol: "none",
        label: { show: false },
        lineStyle: style,
        emphasis: { lineStyle: style },
        blur: { lineStyle: style },
        data: cursorData(at),
      },
    };
  });
}

// The patch that moves every cursor line to `at`
export function cursorPatch(count, at) {
  return Array.from({ length: count }, (_, i) => ({ id: `${CURSOR}-${i}`, markLine: { data: cursorData(at) } }));
}

function cursorData(at) {
  return Number.isFinite(at) ? [{ xAxis: at }] : [];
}

export const Cursor = {
  _listenCursor() {
    this._cursorAt = null;
    this._followWidth = FOLLOW_MS;
    this._ownZoom = false;
    // the page's chosen time; every plot of the page listens
    this.handleEvent("sv-cursor", ({ at }) => {
      if (this._cursorOn()) this._moveCursor(at);
    });
  },

  // a historical plot inside a system view's `sv_plot`
  _cursorOn() {
    return !!(this._windowFetch && this.el.closest("[data-sv-cursor]"));
  },

  // The cursor series to draw with the chart (none outside a system view)
  _cursorSeriesOf(option) {
    if (!this._cursorOn()) return [];
    const css = getComputedStyle(document.documentElement);
    const color = css.getPropertyValue("--color-primary").trim() || "#2563eb";
    return cursorSeries(option, this._cursorAt, { color, width: 2, type: "solid" });
  },

  // A new chart: the time it starts from, and the window around it
  _initCursor() {
    if (!this._cursorOn()) return;
    const at = Number(this.el.closest("[data-sv-cursor]").dataset.svCursor);
    if (Number.isFinite(at)) this._moveCursor(at);
  },

  _moveCursor(at) {
    if (!Number.isFinite(at)) return;
    this._cursorAt = at;
    // the chart is not drawn yet: it starts here
    if (!this._chart || !this._lastOption) return;
    const count = Array.isArray(this._lastOption.xAxis) ? this._lastOption.xAxis.length : 1;
    this._chart.setOption({ series: cursorPatch(count, at) });
    this._follow(at);
  },

  // Centres the window on `at`, keeping its width, and loads the detail of
  // the new window at once when it is not loaded yet: during playback the
  // window moves more often than the wait after a zoom lets a fetch go out.
  _follow(at) {
    const win = followWindow(at, this._followWidth, this._overviewExtent());
    if (!win) return;
    this._ownZoom = true;
    try {
      this._chart.dispatchAction({ type: "dataZoom", startValue: win[0], endValue: win[1] });
    } finally {
      this._ownZoom = false;
    }
    clearTimeout(this._windowTimer);
    if (this._detailState === "loading") this._scheduleWindowFetch();
    else this._fetchWindow();
  },

  // A zoom by the user (wheel, slider, box zoom, reset): its width is the
  // width that follows the cursor from now on
  _noteZoom() {
    if (this._ownZoom || !this._cursorOn()) return;
    queueMicrotask(() => {
      const visible = this._visibleWindow();
      if (visible) this._followWidth = visible[1] - visible[0];
    });
  },
};
