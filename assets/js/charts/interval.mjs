// The history view's session interval on its plot (SecantServiceWeb.SessionInterval).
// A historical plot inside the page's `[data-session-interval]` host follows the
// session bar's `session-interval` window events and reports its own zooms, pans and
// resets as `session-interval:plot`. `null` stands for the whole session.
// Methods of the EChartsChart hook.

import { boundAxes } from "./cursor.mjs";

/** A host's `data-session-interval`: `{from, to}`, null if empty or unreadable, undefined without a host. */
export function parseHost(value) {
  if (value === undefined || value === null) return undefined;
  const [a, b] = String(value).split(",").map(Number);
  return Number.isFinite(a) && Number.isFinite(b) && a < b ? { from: a, to: b } : null;
}

export function zoomAction(interval) {
  return interval
    ? { type: "dataZoom", startValue: interval.from, endValue: interval.to }
    : { type: "dataZoom", start: 0, end: 100 };
}

/** The interval a plot showing `visible` reports: null when that is all of its axis (`full`) or unknown. */
export function reportedWindow(visible, full) {
  if (!visible || !full) return null;
  const [from, to] = visible;
  if (from <= full[0] && to >= full[1]) return null;
  return { from: Math.round(from), to: Math.round(to) };
}

/**
 * The time axis of a plot: the session, widened to the readings' `extent` where they
 * reach beyond it; null without a session. ECharts would slide an interval that
 * leaves the axis back onto the readings instead of showing an empty stretch.
 */
export function plotBounds(start, end, extent) {
  if (!Number.isFinite(start) || !Number.isFinite(end) || start >= end) return null;
  if (!extent) return [start, end];
  return [Math.min(start, extent[0]), Math.max(end, extent[1])];
}

export function covers(outer, inner) {
  return !!outer && !!inner && outer[0] <= inner[0] && outer[1] >= inner[1];
}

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

  // null outside the history view or in a system view
  _intervalBounds() {
    if (!this._windowFetch || this._cursorOn()) return null;
    const host = this.el.closest("[data-session-interval]");
    if (!host || !host.dataset.sessionStart) return null;
    return plotBounds(Number(host.dataset.sessionStart), Number(host.dataset.sessionEnd), this._overviewExtent());
  },

  _withInterval(option) {
    const bounds = this._intervalBounds();
    this._axisBounds = bounds;
    return bounds ? boundAxes(option, bounds) : option;
  },

  // a move the plot makes itself, which the bar must not hear of
  _ownInterval(fn) {
    this._intervalOwn = true;
    try {
      fn();
    } finally {
      this._intervalOwn = false;
    }
  },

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
      // the session grew past the axis (a page open while it records)
      const bounds = this._intervalBounds();
      if (bounds && !covers(this._axisBounds, bounds)) this._rebuild();
      this._chart.dispatchAction(zoomAction(interval));
    });
  },

  // A redraw that keeps the window (a theme change, the other band mode) must tell the
  // bar nothing new.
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
