// The acquisition activity strip: when a channel's controller was acquiring,
// held or idle, along the top of its plot. Pure functions, tested via
// `node --test`; see SecantService.PlotDB.Activity for the entries.
//
// An entry is `[t0, t1, state, extra]`: `t1` is null while it lasts (the
// end of the recorded data), `state` is "acq", "held", "idle" or "run" (a
// run of acquisitions joined at a coarse zoom). `extra` is the end status
// `[code, text]` of an acquisition or hold that did not end in IDLE, or
// `[count, total_ms]` of a run (null where unknown).

import { timeAxes } from "./gaps.mjs";

const ACTIVE = new Set(["acq", "held", "run"]);
const STATES = { acq: "Acquiring", held: "Held", idle: "Idle" };
const STATUS = { 0: "DISABLED", 1: "IDLE", 2: "WARN", 3: "BUSY", 4: "ERROR" };

const endOf = (e) => (e[1] == null ? Infinity : e[1]);
const sameEntry = (a, b) => a[0] === b[0] && a[2] === b[2];

// The entries of `base` with `part` ({from, to, entries}, `to` null: up to
// now) in its place. The part's entries keep their true start and end,
// which can reach past its window: what it covers runs from the earlier of
// its window and its entries to the later.
export function spliceActivity(base, part) {
  if (!part) return base || [];
  const entries = part.entries || [];
  const lo = Math.min(part.from ?? -Infinity, ...entries.map((e) => e[0]));
  const hi = Math.max(part.to ?? Infinity, ...entries.map(endOf));
  const outside = [];
  (base || []).forEach((e) => {
    const end = endOf(e);
    if (end <= lo || e[0] >= hi) outside.push(e);
    else {
      // what lies outside the part (a run cut at its edges)
      if (e[0] < lo) outside.push([e[0], lo, e[2], e[3]]);
      if (end > hi) outside.push([hi, e[1], e[2], e[3]]);
    }
  });
  return tidy([...outside, ...entries]);
}

// Live changes `{closed, open}` on top of `entries`: each one ends what
// was open, puts the entry it closed (once) and opens the new one, if any.
export function applyActivityEvents(entries, events = []) {
  let out = entries || [];
  events.forEach(({ closed, open }) => {
    out = out.filter((e) => e[1] != null);
    if (closed) out = [...out.filter((e) => !sameEntry(e, closed)), closed];
    if (open) out = [...out, open];
  });
  return tidy(out);
}

// The entries to draw: the overview with the detail of the zoomed window
// in its place, and the live changes on top.
export function mergeActivity(overview, detail, events = []) {
  return applyActivityEvents(spliceActivity(overview, detail), events);
}

// in time order, each entry once (a finished one before an open one with
// the same start: the open one is older news)
function tidy(entries) {
  const sorted = [...entries].sort((a, b) => a[0] - b[0] || (a[1] == null) - (b[1] == null));
  const out = [];
  sorted.forEach((e) => {
    if (!out.some((o) => sameEntry(o, e))) out.push(e);
  });
  return out;
}

// The marks of the strip at a zoom of `pxPerMs`: acquisitions, holds and
// runs, each at least `minPx` wide. Those less than `minPx` apart join into
// one run (an acquisition and its holds, back to back, stay as they are
// unless such a run takes them in). An ongoing entry is never joined.
// Each mark: {t0, t1, s, x, d0, d1}, `t0`/`t1`/`x` as in its entry (`t1`
// null: ongoing), drawn from `d0` to `d1` (Infinity: the right edge).
export function stripMarks(entries, pxPerMs, minPx = 3) {
  const minMs = pxPerMs > 0 ? minPx / pxPerMs : 0;
  const active = (entries || []).filter((e) => ACTIVE.has(e[2]));
  const marks = [];
  let group = [];
  let joined = false;

  const flush = () => {
    if (group.length === 0) return;
    if (joined) marks.push(runMark(group, minMs));
    else group.forEach((e) => marks.push(entryMark(e, minMs)));
    group = [];
    joined = false;
  };

  active.forEach((e) => {
    const last = group[group.length - 1];
    if (last && last[1] != null && e[1] != null) {
      const gap = e[0] - last[1];
      if (gap === 0 || gap < minMs) {
        if (gap > 0) joined = true;
        group.push(e);
        return;
      }
    }
    flush();
    group = [e];
  });
  flush();
  return marks;
}

function entryMark(e, minMs) {
  const d1 = e[1] == null ? Infinity : Math.max(e[1], e[0] + minMs);
  return { t0: e[0], t1: e[1], s: e[2], x: e[3] ?? null, d0: e[0], d1 };
}

// A run of the group's entries: how many acquisitions (an acquisition and
// the holds right after it count once) and how long they took, or null if
// a run in it does not know
function runMark(group, minMs) {
  let count = 0;
  let total = 0;
  let known = true;
  group.forEach((e, k) => {
    if (e[2] === "run") {
      if (e[3]) {
        count += e[3][0];
        total += e[3][1];
      } else known = false;
      return;
    }
    total += e[1] - e[0];
    const prev = group[k - 1];
    const continues = prev && prev[2] !== "run" && prev[1] === e[0];
    if (!continues) count += 1;
  });
  const t0 = group[0][0];
  const t1 = group[group.length - 1][1];
  return { t0, t1, s: "run", x: known ? [count, total] : null, d0: t0, d1: Math.max(t1, t0 + minMs) };
}

// The entries as marks drawn at their true times (for idle time, which has
// no mark of its own)
export const asMarks = (entries) =>
  (entries || []).map((e) => ({ t0: e[0], t1: e[1], s: e[2], x: e[3] ?? null, d0: e[0], d1: endOf(e) }));

// The mark at time t, or null: marks in time order (by `d0`). A widened
// mark can reach over the next, so the latest one covering t wins.
export function activityAt(t, marks) {
  if (!marks || marks.length === 0 || t < marks[0].d0) return null;
  let lo = 0;
  let hi = marks.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (marks[mid].d0 <= t) lo = mid;
    else hi = mid - 1;
  }
  for (let k = lo; k >= 0 && k >= lo - 3; k--) {
    if (t < marks[k].d1) return marks[k];
  }
  return null;
}

// The readout of a mark, one line each: what, when, then how it ended or
// what a run holds. `time` and `duration` format ms.
export function activityText(m, now, { time, duration }) {
  const lines = [];
  if (m.s === "run") {
    const n = m.x && m.x[0];
    lines.push(n ? `${n} acquisition${n === 1 ? "" : "s"}` : "Acquisitions");
  } else {
    lines.push(STATES[m.s] || m.s);
  }
  lines.push(
    m.t1 == null
      ? `since ${time(m.t0)} · ${duration(Math.max(0, now - m.t0))}, ongoing`
      : `${time(m.t0)} → ${time(m.t1)} · ${duration(m.t1 - m.t0)}`,
  );
  if (m.s === "run" && m.x) lines.push(`${duration(m.x[1])} acquiring`);
  if ((m.s === "acq" || m.s === "held") && Array.isArray(m.x)) {
    const [code, text] = m.x;
    const name = STATUS[Math.floor(code / 100)] || String(code);
    lines.push(`ended in ${name}${text ? `: ${text}` : ""}`);
  }
  return lines.join("\n");
}

// --- The strip on the chart (methods of the EChartsChart hook) -------------

// the id of the series that draws the strip on time axis `i`
export const stripId = (i) => `activity-strip-${i}`;

const STRIP_PX = 4; // the strip's height
const MIN_PX = 3; // the narrowest mark
const HOVER_PX = 3; // how far above and below the strip the pointer finds it
const OPACITY = 0.85;

// one hatch tile per colour (the theme's), drawn once
const hatches = new Map();
function hatch(color) {
  if (!hatches.has(color)) {
    const tile = document.createElement("canvas");
    tile.width = 4;
    tile.height = 4;
    const ctx = tile.getContext("2d");
    ctx.strokeStyle = color;
    ctx.lineWidth = 1.2;
    ctx.beginPath();
    // "/" lines across the tile and its corners, so the tiles join up
    [[0, 4, 4, 0], [-2, 2, 2, -2], [2, 6, 6, 2]].forEach(([x0, y0, x1, y1]) => {
      ctx.moveTo(x0, y0);
      ctx.lineTo(x1, y1);
    });
    ctx.stroke();
    hatches.set(color, tile);
  }
  return hatches.get(color);
}

export const ActivityStrip = {
  // Server events of the strip: a change of the controller's state on a
  // live plot, and the activity of a zoomed window (`fetch-activity-window`).
  _listenActivity() {
    this.handleEvent(`activity-chart-${this.el.id}`, (ev) => {
      if (!this._activityOn) return;
      this._activityEvents.push(ev);
      this._activityCache = null;
      this._refreshActivity();
    });
    this.handleEvent(`activity-window-${this.el.id}`, ({ activity }) => this._addActivity(activity));
  },

  // a new chart (the option's `_activity`, or none: no strip)
  _resetActivity(activity) {
    this._activityOn = !!activity;
    this._activityBase = (activity && activity.entries) || [];
    // the time ranges the entries hold unthinned
    this._activityRaw = activity && !activity.aggregated ? [[-Infinity, Infinity]] : [];
    this._activityEvents = [];
    this._activityCache = null;
    this._activityShown = [];
    this._activityReq = 0;
    this._activityAsked = null;
  },

  // The activity of a reply (a window, the overview, a wider live range, an
  // acquisition refresh): its entries in place of those of its window.
  _addActivity(activity) {
    if (!this._activityOn || !activity) return;
    const from = activity.from ?? -Infinity;
    const to = activity.to ?? Infinity;
    this._activityBase = spliceActivity(this._activityBase, { from, to, entries: activity.entries || [] });
    if (!activity.aggregated) this._activityRaw.push([from, to]);
    this._activityCache = null;
    this._refreshActivity();
  },

  _activityEntries() {
    if (!this._activityCache) this._activityCache = applyActivityEvents(this._activityBase, this._activityEvents);
    return this._activityCache;
  },

  // The series that draw the strip, one per time axis: no data, no name
  // (no legend entry), marks above the readings. Their marks come with the
  // patches, once the grid is laid out (`_activityPatches`).
  _activitySeries(option) {
    return timeAxes(option).map(({ xAxisIndex, yAxisIndex }) => ({
      id: stripId(xAxisIndex),
      type: "line",
      data: [],
      silent: true,
      animation: false,
      xAxisIndex,
      yAxisIndex,
      markArea: { silent: true, z: 10, animation: false, label: { show: false }, data: [] },
    }));
  },

  // The marks of every time axis at its zoom and the grid's real top (the
  // composed option's differs by plot mode). Kept for the readout.
  _activityPatches() {
    if (!this._activityOn || !this._chart) return [];
    const entries = this._activityEntries();
    const idle = asMarks(entries.filter((e) => e[2] === "idle"));
    const { fill, held } = this._activityStyle();
    this._activityShown = [];
    return (this._timeAxes || [{ xAxisIndex: 0, gridIndex: 0 }]).map(({ xAxisIndex, gridIndex }) => {
      const geo = this._activityGeometry(xAxisIndex, gridIndex);
      if (!geo) return { id: stripId(xAxisIndex), markArea: { data: [] } };
      const marks = stripMarks(entries, geo.pxPerMs, MIN_PX);
      this._activityShown.push({ xAxisIndex, rect: geo.rect, marks, idle });
      const top = geo.rect.y;
      // the same in every state: a blurred series' marks would fade
      const styled = (style) => ({ itemStyle: style, emphasis: { itemStyle: style }, blur: { itemStyle: style } });
      return {
        id: stripId(xAxisIndex),
        markArea: {
          data: marks.map((m) => [
            { xAxis: m.d0, y: top, ...styled(m.s === "held" ? held : fill) },
            { xAxis: m.d1, y: top + STRIP_PX },
          ]),
        },
      };
    });
  },

  // the grid's rectangle and the time axis' scale as drawn, or null before
  // the chart is laid out
  _activityGeometry(xAxisIndex, gridIndex) {
    const model = this._chart.getModel();
    const rect = model?.getComponent("grid", gridIndex)?.coordinateSystem?.getRect();
    const extent = model?.getComponent("xAxis", xAxisIndex)?.axis?.scale.getExtent();
    if (!rect || !(rect.width > 0) || !extent || !(extent[1] > extent[0])) return null;
    return { rect, pxPerMs: rect.width / (extent[1] - extent[0]) };
  },

  // the status colour of BUSY; a hold hatched in it
  _activityStyle() {
    const css = getComputedStyle(document.documentElement);
    const color = css.getPropertyValue("--sc-st-busy-fill").trim() || "#d49a00";
    return {
      fill: { color, opacity: OPACITY },
      held: { color: { image: hatch(color), repeat: "repeat" }, opacity: OPACITY },
    };
  },

  // the marks again: the zoom, the size or the entries changed
  _refreshActivity() {
    if (!this._activityOn || !this._chart) return;
    this._chart.setOption({ series: this._activityPatches() });
  },

  // The activity of the window shown, when what is there is thinned (an
  // aggregated load): it comes back unthinned for a short enough window,
  // even when the readings need no new load.
  _fetchActivityWindow(visible = this._visibleWindow()) {
    if (!this._activityOn || !this._chart || !visible) return;
    const [from, to] = visible;
    const inside = ([a, b]) => a <= from && b >= to;
    if (this._activityRaw.some(inside)) return;
    // asked already, with room on both sides (a following plot moves often)
    const asked = this._activityAsked;
    if (asked && inside(asked) && asked[1] - asked[0] <= 4 * (to - from)) return;
    const pad = (to - from) / 2;
    this._activityAsked = [Math.floor(from - pad), Math.ceil(to + pad)];
    this.pushEventTo(this.el, "fetch-activity-window", {
      from: this._activityAsked[0],
      to: this._activityAsked[1],
      req: ++this._activityReq,
    });
  },

  // The mark under pixel (x, y), within the strip (and a little around
  // it), idle time included; null elsewhere and where the state is unknown.
  _activityAtPixel(x, y) {
    if (!this._activityOn) return null;
    for (const { xAxisIndex, rect, marks, idle } of this._activityShown || []) {
      if (x < rect.x || x > rect.x + rect.width) continue;
      if (y < rect.y - HOVER_PX || y > rect.y + STRIP_PX + HOVER_PX) continue;
      const t = this._chart.convertFromPixel({ xAxisIndex }, x);
      if (!Number.isFinite(t)) return null;
      return activityAt(t, marks) || activityAt(t, idle);
    }
    return null;
  },
};
