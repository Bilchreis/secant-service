// The history view's session interval on its plot (SecantServiceWeb.SessionInterval):
// a historical plot inside the page's `[data-session-interval]` host opens
// zoomed to the interval, follows the session bar's `session-interval` window
// events, and tells the bar its own zooms, pans and resets as
// `session-interval:plot`. `null` stands for the whole session.
// Its time axis spans the whole session (and any readings outside it), as a
// system view's does: an interval beyond the plot's readings shows as an
// empty stretch, where ECharts would slide a window that leaves its axis
// back onto the readings.
// Methods of the EChartsChart hook (see ./echarts_chart.js).

import { boundAxes } from "./cursor.mjs";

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

/**
 * The time axis of a plot in the history view: the session (`start`, `end`)
 * widened to the readings' `extent` where they reach beyond it. Null
 * without a session.
 */
export function plotBounds(start, end, extent) {
  if (!Number.isFinite(start) || !Number.isFinite(end) || start >= end) return null;
  if (!extent) return [start, end];
  return [Math.min(start, extent[0]), Math.max(end, extent[1])];
}

/** Whether `outer` holds all of `inner`. */
export function covers(outer, inner) {
  return !!outer && !!inner && outer[0] <= inner[0] && outer[1] >= inner[1];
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

  // the time axis this plot spans now, from its host (./interval.mjs
  // plotBounds); null outside the history view or in a system view
  _intervalBounds() {
    if (!this._windowFetch || this._cursorOn()) return null;
    const host = this.el.closest("[data-session-interval]");
    if (!host || !host.dataset.sessionStart) return null;
    return plotBounds(Number(host.dataset.sessionStart), Number(host.dataset.sessionEnd), this._overviewExtent());
  },

  // the option with its time axes spanning the session (see the top)
  _withInterval(option) {
    const bounds = this._intervalBounds();
    this._axisBounds = bounds;
    return bounds ? boundAxes(option, bounds) : option;
  },

  // a move the plot makes itself, which the bar does not hear of
  _ownInterval(fn) {
    this._intervalOwn = true;
    try {
      fn();
    } finally {
      this._intervalOwn = false;
    }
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
    this._ownInterval(() => {
      // the session grew past the axis (a page open while it records): the
      // axis is drawn again to span it, or the window would slide
      const bounds = this._intervalBounds();
      if (bounds && !covers(this._axisBounds, bounds)) this._rebuild();
      this._chart.dispatchAction(zoomAction(interval));
    });
  },

  // A zoom, pan or reset (./echarts_chart.js `moved`): unless the plot made
  // it itself, the bar hears of the window now shown. A redraw that keeps
  // the window (a theme change, the other band mode) tells it nothing new.
  _noteInterval() {
    if (this._intervalOwn || !this._intervalOn()) return;
    queueMicrotask(() => {
      if (!this._chart) return;
      const shown = reportedWindow(this._visibleWindow(), this._axisBounds || this._overviewExtent());
      if (sameInterval(shown, this._intervalShown)) return;
      this._intervalShown = shown;
      window.dispatchEvent(new CustomEvent("session-interval:plot", { detail: shown }));
    });
  },
};
