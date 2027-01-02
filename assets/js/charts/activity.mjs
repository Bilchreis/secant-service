// The acquisition activity strip along the top of a plot: when the channel's
// controller was acquiring, held or idle.
//
// An entry is `[t0, t1, state, extra]`. `t1` is null while it lasts. `state` is
// "acq", "held", "idle" or "merged" (acquisitions joined at a coarse zoom). `extra` is
// `[name, text]` of the end status of an acquisition or hold that did not end in
// IDLE, `[count, total_ms]` of a merged entry, or null.

import { countUntil } from "./follow.mjs";
import { timeAxes } from "./gaps.mjs";

const ACTIVE = new Set(["acq", "held", "merged"]);
const STATES = { acq: "Acquiring", held: "Held", idle: "Idle" };

const endOf = (e) => (e[1] == null ? Infinity : e[1]);
const sameEntry = (a, b) => a[0] === b[0] && a[2] === b[2];

// The entries of `base` with `part` ({from, to, entries}, `to` null: up to now) in
// its place. The part covers from the earlier of its window and its entries to the
// later, as entries keep their true start and end.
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
      if (e[0] < lo) outside.push([e[0], lo, e[2], e[3]]);
      if (end > hi) outside.push([hi, e[1], e[2], e[3]]);
    }
  });
  return tidy([...outside, ...entries]);
}

// Live changes `{closed, open}` on top of `entries`: each ends what was open, puts the
// entry it closed (once) and opens the new one, if any.
export function applyActivityEvents(entries, events = []) {
  let out = entries || [];
  events.forEach(({ closed, open }) => {
    out = out.filter((e) => e[1] != null);
    if (closed) out = [...out.filter((e) => !sameEntry(e, closed)), closed];
    if (open) out = [...out, open];
  });
  return tidy(out);
}

export function mergeActivity(overview, detail, events = []) {
  return applyActivityEvents(spliceActivity(overview, detail), events);
}

// In time order, each entry once: a finished one wins over an open one with the same
// start, which is older news.
function tidy(entries) {
  const sorted = [...entries].sort((a, b) => a[0] - b[0] || (a[1] == null) - (b[1] == null));
  const out = [];
  sorted.forEach((e) => {
    if (!out.some((o) => sameEntry(o, e))) out.push(e);
  });
  return out;
}

// The marks of the strip at a zoom of `pxPerMs`, each at least `minPx` wide. Those
// less than `minPx` apart are merged into one, but for an ongoing entry, and for an
// acquisition and its holds alone. A mark is {t0, t1, s, x, d0, d1}: its entry, drawn
// from `d0` to `d1` (Infinity: the right edge).
export function stripMarks(entries, pxPerMs, minPx = 3) {
  const minMs = pxPerMs > 0 ? minPx / pxPerMs : 0;
  const active = (entries || []).filter((e) => ACTIVE.has(e[2]));
  const marks = [];
  let group = [];
  let joined = false;

  const flush = () => {
    if (group.length === 0) return;
    if (joined) marks.push(mergedMark(group, minMs));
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

// An acquisition and the holds right after it count once. The count and the time are
// null if a merged entry in the group does not know them.
function mergedMark(group, minMs) {
  let count = 0;
  let total = 0;
  let known = true;
  group.forEach((e, k) => {
    if (e[2] === "merged") {
      if (e[3]) {
        count += e[3][0];
        total += e[3][1];
      } else known = false;
      return;
    }
    total += e[1] - e[0];
    const prev = group[k - 1];
    const continues = prev && prev[2] !== "merged" && prev[1] === e[0];
    if (!continues) count += 1;
  });
  const t0 = group[0][0];
  const t1 = group[group.length - 1][1];
  return { t0, t1, s: "merged", x: known ? [count, total] : null, d0: t0, d1: Math.max(t1, t0 + minMs) };
}

// For idle time, which has no mark of its own.
export const asMarks = (entries) =>
  (entries || []).map((e) => ({ t0: e[0], t1: e[1], s: e[2], x: e[3] ?? null, d0: e[0], d1: endOf(e) }));

// The mark at time t, or null; `marks` are ordered by `d0`. A widened mark can reach
// over the next, so the latest one covering t wins.
export function activityAt(t, marks) {
  const last = countUntil(marks || [], t, (m) => m.d0) - 1;
  for (let k = last; k >= 0 && k >= last - 3; k--) {
    if (t < marks[k].d1) return marks[k];
  }
  return null;
}

// The readout of a mark: what, when, then how it ended or what a merged one holds. `time`
// and `duration` format ms.
export function activityText(m, now, { time, duration }) {
  const lines = [];
  if (m.s === "merged") {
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
  if (m.s === "merged" && m.x) lines.push(`${duration(m.x[1])} acquiring`);
  if ((m.s === "acq" || m.s === "held") && Array.isArray(m.x)) {
    const [name, text] = m.x;
    lines.push(`ended in ${name}${text ? `: ${text}` : ""}`);
  }
  return lines.join("\n");
}

export const stripId = (i) => `activity-strip-${i}`;

const STRIP_PX = 4; // the strip's height
const MIN_PX = 3; // the narrowest mark
const HOVER_PX = 3; // how far above and below the strip the pointer finds it
const OPACITY = 0.85;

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
    // across the tile and its corners, so that the tiles join up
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
  _listenActivity() {
    this.handleEvent(`activity-chart-${this.el.id}`, (ev) => {
      if (!this._activityOn) return;
      this._activityEvents.push(ev);
      this._activityCache = null;
      this._refreshActivity();
    });
    this.handleEvent(`activity-window-${this.el.id}`, ({ activity }) => this._addActivity(activity));
  },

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

  // One series per time axis without data or name (so no legend entry). The marks come
  // with the patches, once the grid is laid out.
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

  // At the grid's real top, as the composed option's differs by plot mode. The marks
  // are kept for the readout.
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

  // null before the chart is laid out
  _activityGeometry(xAxisIndex, gridIndex) {
    const model = this._chart.getModel();
    const rect = model?.getComponent("grid", gridIndex)?.coordinateSystem?.getRect();
    const extent = model?.getComponent("xAxis", xAxisIndex)?.axis?.scale.getExtent();
    if (!rect || !(rect.width > 0) || !extent || !(extent[1] > extent[0])) return null;
    return { rect, pxPerMs: rect.width / (extent[1] - extent[0]) };
  },

  // the status colour of BUSY; a hold is hatched in it
  _activityStyle() {
    const css = getComputedStyle(document.documentElement);
    const color = css.getPropertyValue("--sc-st-busy-fill").trim() || "#d49a00";
    return {
      fill: { color, opacity: OPACITY },
      held: { color: { image: hatch(color), repeat: "repeat" }, opacity: OPACITY },
    };
  },

  _refreshActivity() {
    if (!this._activityOn || !this._chart) return;
    this._chart.setOption({ series: this._activityPatches() });
  },

  // Asks for the window shown when what is there is thinned: a short enough window
  // comes back unthinned, even when the readings need no new load.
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

  // The mark under pixel (x, y), idle time included; null off the strip and where the
  // state is unknown.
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
