// The history view's session interval on its plot (SecantServiceWeb.SessionInterval):
// a historical plot inside the page's `[data-session-interval]` host opens
// zoomed to the interval, follows the session bar's `session-interval` window
// events, and tells the bar its own zooms, pans and resets as
// `session-interval:plot`. `null` stands for the whole session.
// Methods of the EChartsChart hook (see ./echarts_chart.js).

/**
 * The interval in a host's `data-session-interval`: `{from, to}`, null for
 * the whole session ("" or anything unreadable), undefined without a host.
 */
export function parseHost(value) {
  if (value === undefined || value === null) return undefined;
  const [a, b] = String(value).split(",").map(Number);
  return Number.isFinite(a) && Number.isFinite(b) && a < b ? { from: a, to: b } : null;
}

/** The chart action that shows `interval`, or everything for null. */
export function zoomAction(interval) {
  return interval
    ? { type: "dataZoom", startValue: interval.from, endValue: interval.to }
    : { type: "dataZoom", start: 0, end: 100 };
}

/**
 * The interval a plot showing `visible` stands for: null when it shows all
 * its readings (`full`), or when nothing is known.
 */
export function reportedWindow(visible, full) {
  if (!visible || !full) return null;
  const [from, to] = visible;
  if (from <= full[0] && to >= full[1]) return null;
  return { from: Math.round(from), to: Math.round(to) };
}

/** Whether two intervals (or nulls) are the same, to the millisecond. */
export function sameInterval(a, b) {
  if (!a || !b) return !a && !b;
  return Math.abs(a.from - b.from) < 1 && Math.abs(a.to - b.to) < 1;
}

export const SessionIntervalPlot = {
  _listenInterval() {
    this._intervalOwn = false;
    this._intervalShown = undefined;
    this._onSessionInterval = (e) => {
      if (this._intervalOn()) this._applyInterval(e.detail ?? null);
    };
    window.addEventListener("session-interval", this._onSessionInterval);
  },

  _unlistenInterval() {
    window.removeEventListener("session-interval", this._onSessionInterval);
  },

  _intervalOn() {
    return !!(this._chart && this._windowFetch && this.el.closest("[data-session-interval]"));
  },

  // a new plot opens at the page's interval
  _initInterval() {
    if (!this._intervalOn()) return;
    const host = this.el.closest("[data-session-interval]");
    const interval = parseHost(host.dataset.sessionInterval);
    this._intervalShown = null;
    if (interval) this._applyInterval(interval);
  },

  _applyInterval(interval) {
    this._intervalShown = interval;
    this._intervalOwn = true;
    try {
      this._chart.dispatchAction(zoomAction(interval));
    } finally {
      this._intervalOwn = false;
    }
  },

  // A zoom, pan or reset (./echarts_chart.js `moved`): unless the plot made
  // it itself, the bar hears of the window now shown. A redraw that keeps
  // the window (a theme change, the other band mode) tells it nothing new.
  _noteInterval() {
    if (this._intervalOwn || !this._intervalOn()) return;
    queueMicrotask(() => {
      if (!this._chart) return;
      const shown = reportedWindow(this._visibleWindow(), this._overviewExtent());
      if (sameInterval(shown, this._intervalShown)) return;
      this._intervalShown = shown;
      window.dispatchEvent(new CustomEvent("session-interval:plot", { detail: shown }));
    });
  },
};
