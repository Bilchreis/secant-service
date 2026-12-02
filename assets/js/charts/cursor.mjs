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

// `option` with every time axis fixed to `bounds` ([start, end] of the
// session): a plot's readings can end long before the session does (values
// are recorded when they change), and the cursor must stay inside the axis.
export function boundAxes(option, bounds) {
  if (!bounds) return option;
  const [min, max] = bounds;
  const bound = (ax) => (ax && ax.type === "time" ? { ...ax, min, max } : ax);
  const xAxis = Array.isArray(option.xAxis) ? option.xAxis.map(bound) : bound(option.xAxis);
  return xAxis === undefined ? option : { ...option, xAxis };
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
      else if (this._arrayCursorOn()) this._showReadingAt(at);
    });
  },

  // a historical plot inside a system view's `sv_plot`
  _cursorOn() {
    return !!(this._windowFetch && this.el.closest("[data-sv-cursor]"));
  },

  // [start, end] of the session the view shows, or null
  _cursorBounds() {
    const host = this.el.closest("[data-sv-cursor]");
    const start = Number(host?.dataset.svStart);
    const end = Number(host?.dataset.svEnd);
    return host && host.dataset.svStart && Number.isFinite(start) && Number.isFinite(end) && start < end
      ? [start, end]
      : null;
  },

  // A system view's plot: its time axes fixed to the session, and its cursor
  // series (both nothing outside a system view)
  _withCursor(option) {
    if (!this._cursorOn()) return option;
    const bounded = boundAxes(option, this._cursorBounds());
    // a heatmap's colour scale covers its own series, not the cursor's
    const scoped = (vm) => (vm && vm.seriesIndex == null ? { ...vm, seriesIndex: 0 } : vm);
    const visualMap = Array.isArray(bounded.visualMap)
      ? bounded.visualMap.map(scoped)
      : bounded.visualMap && scoped(bounded.visualMap);
    return {
      ...bounded,
      ...(visualMap ? { visualMap } : {}),
      series: [...(bounded.series || []), ...this._cursorSeriesOf(bounded)],
    };
  },

  // The cursor series to draw with the chart (none outside a system view)
  _cursorSeriesOf(option) {
    if (!this._cursorOn()) return [];
    const css = getComputedStyle(document.documentElement);
    const color = css.getPropertyValue("--color-primary").trim() || "#2563eb";
    return cursorSeries(option, this._cursorAt, { color, width: 2, type: "solid" });
  },

  // a long-array plot (one reading at a time, on an index axis) inside a
  // system view's `sv_plot`: it shows the reading at the chosen time
  _arrayCursorOn() {
    return !!(this._arrayTimes && this.el.closest("[data-sv-cursor]"));
  },

  // A new chart: the time it starts from, and the window around it (or, for
  // a long array, the reading then)
  _initCursor() {
    if (!this._cursorOn() && !this._arrayCursorOn()) return;
    const at = Number(this.el.closest("[data-sv-cursor]").dataset.svCursor);
    if (!Number.isFinite(at)) return;
    if (this._cursorOn()) this._moveCursor(at);
    else this._showReadingAt(at);
  },

  // The reading of a long-array plot at or before `at`, loaded from the
  // server (the slider lists only the newest readings); the slider shows it
  // when it is one of them.
  _showReadingAt(at) {
    if (!Number.isInteger(at)) return;
    const times = this._arrayTimes || [];
    let idx = -1;
    for (let i = 0; i < times.length && times[i] <= at; i++) idx = i;
    this._scrubIndex = idx === times.length - 1 ? null : Math.max(idx, 0);
    this._renderScrub();
    clearTimeout(this._scrubTimer);
    const cached = idx >= 0 && this._liveReadings && this._liveReadings.get(times[idx]);
    if (cached) {
      this._wantT = null;
      this._applySnapshot(cached);
      return;
    }
    this._wantT = at;
    this._scrubTimer = setTimeout(() => this.pushEventTo(this.el, "fetch-array-reading", { t: at }), 120);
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
    const win = followWindow(at, this._followWidth, this._cursorBounds() || this._overviewExtent());
    if (!win) return;
    this._ownZoom = true;
    try {
      this._chart.dispatchAction({ type: "dataZoom", startValue: win[0], endValue: win[1] });
    } finally {
      this._ownZoom = false;
    }
    clearTimeout(this._windowTimer);
    // after a failure, or while a fetch is in flight, fetch only once the
    // cursor rests (the wait after a zoom): playback does not retry a failing
    // fetch on every tick
    if (this._detailState === "loading" || this._detailState === "failed") this._scheduleWindowFetch();
    else this._fetchWindow();
  },

  // puts the line back at the chosen time (after the reset tool)
  _restoreCursor() {
    if (!this._cursorOn() || this._cursorAt == null) return;
    queueMicrotask(() => {
      if (!this._chart || !this._lastOption) return;
      const count = Array.isArray(this._lastOption.xAxis) ? this._lastOption.xAxis.length : 1;
      this._chart.setOption({ series: cursorPatch(count, this._cursorAt) });
    });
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
