// The recording gaps of a plot: where its lines, bands and heatmaps break, and the
// shaded regions. The server's part is SecantService.PlotDB.Gaps.
import { countUntil } from "./follow.mjs";

const MIN_GAP_MS = 2000;
const FALLBACK_FACTOR = 5;
const FALLBACK_MIN_MS = 60_000;
const GAP_MARKER_SIZE = 5;

const startOf = (item) => item[0];
const end = (g) => (g[1] == null ? Infinity : g[1]);
const gapOf = (g0, g1, reason) => (reason == null ? [g0, g1] : [g0, g1, reason]);

// Joins the gaps of all `sets`, then applies the live open and close events.
export function mergeGaps(sets, liveEvents = []) {
  let gaps = [];
  sets.forEach((set) => (set || []).forEach(([g0, g1, r]) => gaps.push(gapOf(g0, g1 == null ? null : g1, r))));

  [...liveEvents]
    .sort((a, b) => a.ms - b.ms || (a.at || 0) - (b.at || 0))
    .forEach((ev) => {
      if (ev.kind === "open") {
        gaps.push(gapOf(ev.ms, null, ev.reason));
      } else {
        let best = -1;
        gaps.forEach((g, k) => {
          if (g[1] == null && g[0] <= ev.ms && (best < 0 || g[0] > gaps[best][0])) best = k;
        });
        if (best >= 0) gaps[best] = gapOf(gaps[best][0], Math.max(ev.ms, gaps[best][0]), gaps[best][2]);
      }
    });

  // an open gap gives way to a finite one with the same start, which takes its
  // reason when it has none
  const finite = new Map();
  gaps.forEach((g) => g[1] != null && !finite.has(g[0]) && finite.set(g[0], g));
  gaps.forEach((g) => {
    const f = g[1] == null && finite.get(g[0]);
    if (f && f[2] == null && g[2] != null) f[2] = g[2];
  });
  gaps = gaps.filter((g) => g[1] != null || !finite.has(g[0]));

  gaps.sort((a, b) => a[0] - b[0]);
  const out = [];
  gaps.forEach((g) => {
    const last = out[out.length - 1];
    if (last && g[0] <= end(last)) {
      if (end(g) > end(last)) last[1] = g[1];
      if (last[2] == null && g[2] != null) last[2] = g[2];
    } else {
      out.push(gapOf(g[0], g[1], g[2]));
    }
  });
  return out;
}

// For a session without recording spans: gaps from the spacing of the points.
export function spacingGaps(data, pollMs, widthAt = () => 0) {
  const gaps = [];
  for (let k = 1; k < data.length; k++) {
    const a = data[k - 1][0];
    const b = data[k][0];
    if (b <= a) continue;
    // more than 5 poll intervals (or buckets) apart, and at least a minute
    if (b - a > FALLBACK_FACTOR * Math.max(pollMs, widthAt(a, b)) && b - a >= FALLBACK_MIN_MS) gaps.push([a, b]);
  }
  return gaps;
}

const overlap = (a, b, g) => Math.min(b, end(g)) - Math.max(a, g[0]);

// Breaks a line at each qualifying gap, and adds those gaps to `used`.
export function breakLine(data, gaps, { widthAt = () => 0, used } = {}) {
  if (gaps.length === 0 || data.length < 2) return { data, breaks: [] };
  const breakAt = new Map(); // pair index -> gap
  gaps.forEach((g) => {
    const min = Math.max(MIN_GAP_MS, widthAt(g[0], end(g)));
    let best = -1;
    let bestOverlap = 0;
    let k = firstPairFrom(data, g[0]);
    for (; k < data.length - 1; k++) {
      const a = data[k][0];
      const b = data[k + 1][0];
      if (a >= end(g)) break;
      if (b <= a) continue;
      const o = overlap(a, b, g);
      if (o > bestOverlap) {
        best = k;
        bestOverlap = o;
      }
    }
    if (best >= 0 && bestOverlap >= min) {
      if (used) used.add(g);
      if (!breakAt.has(best)) breakAt.set(best, g);
    }
  });
  if (breakAt.size === 0) return { data, breaks: [] };

  const out = [];
  const breaks = [];
  data.forEach((p, k) => {
    out.push(p);
    const g = breakAt.get(k);
    if (!g) return;
    const a = p[0];
    const x = Math.min(Math.max(g[0], a), data[k + 1][0]);
    if (x > a) out.push([x, p[1]]);
    out.push([x, null]);
    breaks.push(x);
  });
  return { data: out, breaks };
}

// The index of the pair that starts at the last point at or before t. Data is in
// time order; a few out of order are harmless, as the scan then starts earlier.
function firstPairFrom(data, t) {
  return Math.max(0, countUntil(data, t, startOf) - 2);
}

// Breaks a setpoint's line at each qualifying gap and resumes it at the gap's end.
export function breakHeld(data, gaps, { widthAt = () => 0, used } = {}) {
  const qualifying = gaps.filter((g) => end(g) - g[0] >= Math.max(MIN_GAP_MS, widthAt(g[0], end(g))));
  if (qualifying.length === 0 || data.length === 0) return data;
  const out = [];
  let value;
  let i = 0;
  for (const g of qualifying) {
    while (i < data.length && data[i][0] <= g[0]) {
      out.push(data[i]);
      value = data[i][1];
      i++;
    }
    if (value !== undefined) {
      out.push([g[0], value], [g[0], null]);
      if (used) used.add(g);
    }
    const stop = end(g);
    while (i < data.length && data[i][0] < stop) {
      value = data[i][1];
      i++;
    }
    if (g[1] == null) return out;
    if (value !== undefined && !(i < data.length && data[i][0] === g[1])) out.push([g[1], value]);
  }
  while (i < data.length) out.push(data[i++]);
  return out;
}

// Breaks band rows ({t, ...} or null) wherever the line broke between two of them.
export function breakRows(rows, breaks) {
  if (breaks.length === 0) return rows;
  const out = [];
  let b = 0;
  const sorted = [...breaks].sort((x, y) => x - y);
  rows.forEach((r, k) => {
    const prev = k > 0 ? rows[k - 1] : null;
    if (r && prev) {
      while (b < sorted.length && sorted[b] < prev.t) b++;
      if (b < sorted.length && sorted[b] < r.t) out.push(null);
    }
    out.push(r);
  });
  return out;
}

// Ends heatmap rows at the earliest qualifying or open gap.
export function clipRowEnds(times, ends, gaps, { widthAt = () => 0, used } = {}) {
  if (gaps.length === 0) return ends;
  const out = ends.slice();
  let first = 0;
  for (let k = 0; k < times.length; k++) {
    const t = times[k];
    const e = ends[k];
    while (first < gaps.length && end(gaps[first]) <= t) first++;
    for (let j = first; j < gaps.length && gaps[j][0] < e; j++) {
      const g = gaps[j];
      const ge = end(g);
      const reaches = g[1] == null || Math.min(e, ge) - Math.max(t, g[0]) >= Math.max(MIN_GAP_MS, widthAt(g[0], ge));
      if (!reaches) continue;
      if (out[k] === e) out[k] = Math.min(e, Math.max(t, g[0]));
      if (!used) break;
      used.add(g);
    }
  }
  return out;
}

// The marked gap under time t, or null. `regions` are in time order and do not overlap.
export function gapAt(t, regions) {
  const region = regions[countUntil(regions, t, startOf) - 1];
  return region && t < end(region) ? region : null;
}

const REASONS = {
  disconnected: "Node disconnected",
  deactivated: "Node deactivated",
  stopped: "Recording stopped",
  interrupted: "Recording interrupted",
};

// The readout of a gap: what, why, when. `time` and `duration` format ms; passed in,
// as their module needs a browser.
export function gapText(g, now, { time, duration }) {
  const lines = ["Not recorded"];
  if (REASONS[g[2]]) lines.push(REASONS[g[2]]);
  lines.push(
    g[1] == null
      ? `since ${time(g[0])} · ${duration(Math.max(0, now - g[0]))}, ongoing`
      : `${time(g[0])} → ${time(g[1])} · ${duration(g[1] - g[0])}`,
  );
  return lines.join("\n");
}

// A shaded area for each region (an open one to the right edge), and a dashed line
// at each start and end.
export function regionMarks(regions) {
  return {
    areas: regions.map((g) => [{ xAxis: g[0] }, { xAxis: end(g) }]),
    lines: regions.flatMap((g) => (g[1] == null ? [{ xAxis: g[0] }] : [{ xAxis: g[0] }, { xAxis: g[1] }])),
  };
}

export const regionId = (i) => `gap-regions-${i}`;

// For each time axis of `option`: its index, its grid and the first value axis of
// that grid.
export function timeAxes(option) {
  const xAxes = Array.isArray(option.xAxis) ? option.xAxis : [option.xAxis || {}];
  const yAxes = Array.isArray(option.yAxis) ? option.yAxis : [option.yAxis || {}];
  return xAxes.map((x, i) => {
    const grid = (x && x.gridIndex) || 0;
    const y = yAxes.findIndex((ax) => ((ax && ax.gridIndex) || 0) === grid);
    return { xAxisIndex: i, yAxisIndex: y < 0 ? 0 : y, gridIndex: grid };
  });
}

// One series per time axis that only carries the marks, without a name, so that it
// has no legend entry.
export function regionSeries(option, regions, { area, line }) {
  const { areas, lines } = regionMarks(regions);
  return timeAxes(option).map(({ xAxisIndex, yAxisIndex }) => ({
    id: regionId(xAxisIndex),
    type: "line",
    data: [],
    silent: true,
    animation: false,
    xAxisIndex,
    yAxisIndex,
    markArea: { silent: true, z: 0, animation: false, label: { show: false }, ...area, data: areas },
    markLine: { silent: true, z: 1, animation: false, symbol: "none", label: { show: false }, ...line, data: lines },
  }));
}

export function regionPatches(count, regions) {
  const { areas, lines } = regionMarks(regions);
  return Array.from({ length: count }, (_, i) => ({
    id: regionId(i),
    markArea: { data: areas },
    markLine: { data: lines },
  }));
}

// The marker of each drawn series that shows readings as points (undefined: the
// theme's default), null for the others: band helpers, heatmaps, state bands. A
// custom plot's stacked areas (`_stacked`) do show readings.
export function seriesSymbols(series) {
  return (series || []).map((s) => (s && s.type === "line" && (!s.stack || s._stacked) ? s.symbol : null));
}

// The indexes of a custom plot's stacked areas. ECharts stacks points by position,
// so these are never sampled.
export function stackedSeries(series) {
  return new Set((series || []).flatMap((s, j) => (s && s._stacked ? [j] : [])));
}

export const hasNull = (data) => data.some((p) => Array.isArray(p) && p[1] == null);

// Indexes of readings a break left on their own: without a marker they would not
// show at all.
export function isolatedPoints(data) {
  const out = new Set();
  if (!hasNull(data)) return out;
  const gone = (k) => k < 0 || k >= data.length || data[k][1] == null;
  data.forEach((p, k) => {
    if (p[1] != null && gone(k - 1) && gone(k + 1)) out.add(k);
  });
  return out;
}

export const Gaps = {
  _listenGaps() {
    this._gapLive = [];
    this.handleEvent(`gap-chart-${this.el.id}`, (ev) => {
      this._gapLive.push(ev);
      this._gapsChanged();
    });
  },

  _resetGaps(gaps) {
    this._gapsOn = !!gaps;
    this._gapSets = gaps ? [gaps.gaps || []] : [];
    this._gapFallback = (gaps && gaps.fallback) || {};
    this._liveRanges = [];
    this._gapCache = null;
  },

  _addGaps({ gaps, fallback }) {
    if (!this._gapsOn) return;
    if (Array.isArray(gaps)) this._gapSets.push(gaps);
    if (fallback) this._gapFallback = fallback;
    this._gapCache = null;
  },

  _gapsChanged() {
    this._gapCache = null;
    this._dataDirty = true;
    // a historical chart has no flush loop: redraw now
    if (this._chart && !this._rangeButtons) this._chart.setOption({ series: this._seriesPatch() });
  },

  _gapList() {
    if (!this._gapCache) this._gapCache = mergeGaps(this._gapSets || [], this._gapLive || []);
    return this._gapCache;
  },

  // The bucket width (ms) a gap is judged at: that of the finest part of the plot
  // it reaches into, 0 for raw readings.
  _gapWidth(g0, g1) {
    if (this._rangeButtons) {
      if (g1 >= this._rawFrom) return 0;
      let w = null;
      (this._liveRanges || []).forEach((r) => {
        if (r.from <= g1 && r.to >= g0) w = w == null ? r.bucket_ms : Math.min(w, r.bucket_ms);
      });
      return w == null ? 0 : w;
    }
    const res = this._resolution;
    const wo = res && res.aggregated ? res.bucket_ms || 0 : 0;
    const d = this._detail;
    if (d && g0 <= d.to && g1 >= d.from) return Math.min(d.aggregated ? d.bucket_ms || 0 : 0, wo);
    return wo;
  },

  _isHeldSeries(idx) {
    return !!(this._targetIdx && this._targetIdx.has(String(idx)));
  },

  // a heatmap or its element lines, not a struct
  _gapArray() {
    return !!(this._isArrayPlot && this._isArrayPlot());
  },

  // The data of buffer `idx` with its breaks, and the times it broke at. An array
  // plot's buffer is heatmap cells, not a line, and stays as it is.
  _broken(idx) {
    const d = this._seriesData[idx] || [];
    if (!this._gapsOn || this._gapArray()) return { data: d, breaks: [] };
    const widthAt = (a, b) => this._gapWidth(a, b);
    let gaps = this._gapList();
    const poll = this._gapFallback[idx];
    // inferred gaps stay apart: each spacing breaks its own pair
    if (poll && !this._rangeButtons)
      gaps = [...gaps, ...spacingGaps(d, poll, widthAt)].sort((a, b) => a[0] - b[0]);
    if (gaps.length === 0) return { data: d, breaks: [] };
    // inferred gaps are not in `_gapList()`, so they are never marked
    const used = this._marked;
    if (this._isHeldSeries(idx)) return { data: breakHeld(d, gaps, { widthAt, used }), breaks: [] };
    return breakLine(d, gaps, { widthAt, used });
  },

  // with its breaks, then a setpoint's hold to the end
  _drawnData(idx) {
    const { data } = this._broken(idx);
    return this._isHeldSeries(idx) ? this._heldTarget(data) : data;
  },

  _lineBreaks(src) {
    return this._gapsOn ? this._broken(src).breaks : [];
  },

  _elementLine(data) {
    if (!this._gapsOn || this._gapList().length === 0) return data;
    const widthAt = (a, b) => this._gapWidth(a, b);
    return breakLine(data, this._gapList(), { widthAt, used: this._marked }).data;
  },

  _heatRowEnds(times, ends, used) {
    if (!this._gapsOn || this._gapList().length === 0) return ends;
    return clipRowEnds(times, ends, this._gapList(), { widthAt: (a, b) => this._gapWidth(a, b), used });
  },

  // A heatmap's rows from its cells [t, index, value] in time order: the reading
  // times, and the time each holds until (the next reading; for the last one now
  // when live, else one typical interval).
  _heatRows(timeAt, n, live) {
    const starts = [];
    const times = [];
    for (let j = 0; j < n; j++) {
      const t = timeAt(j);
      if (j === 0 || t !== times[times.length - 1]) {
        starts.push(j);
        times.push(t);
      }
    }
    const g = times.length;
    const lastSpan = g > 1 ? times[g - 1] - times[g - 2] : 1000;
    const held = times.map((t, k) => (k + 1 < g ? times[k + 1] : live ? Math.max(Date.now(), t) : t + lastSpan));
    return { starts, times, held };
  },

  // Call before the series data is computed: the breaks collect the gaps they used.
  _markBegin() {
    this._marked = this._gapsOn ? new Set() : null;
    this._regions = null;
  },

  // Call after it: the regions are the gaps marked, plus those at the ends of the
  // readings (`_edgeGap`).
  _markEnd() {
    if (!this._marked) return;
    if (this._gapList().length === 0) {
      this._regions = [];
      return;
    }
    if (this._gapArray() && this._arrayMode !== "lines") {
      const cells = this._seriesData[0] || [];
      const { times, held } = this._heatRows((j) => cells[j][0], cells.length, !!this._rangeButtons);
      this._heatRowEnds(times, held, this._marked);
    }
    const span = this._readingSpan();
    const marked = this._marked;
    this._regions = this._gapList().filter((g) => marked.has(g) || this._edgeGap(g, span));
  },

  // The first and last recorded reading, without the points added to draw them;
  // null without any.
  _readingSpan() {
    let first = Infinity;
    let last = -Infinity;
    Object.values(this._seriesData || {}).forEach((d) => {
      if (!d || d.length === 0) return;
      first = Math.min(first, this._pointTs(d[0]));
      last = Math.max(last, this._pointTs(d[d.length - 1]));
    });
    return first === Infinity ? null : { first, last };
  },

  // A gap at an end of the readings shows though no line breaks there: no reading
  // after it yet, or none before it (a live range trimmed it, or the plot was opened
  // during the gap).
  _edgeGap(g, span) {
    if (!span) return true;
    return end(g) > span.last || g[0] < span.first;
  },

  _gapRegions() {
    return this._regions || [];
  },

  // The data patch of drawn series `j` where gaps matter, else null: number lines
  // (also with an empty gap list, for their inferred breaks), and array element lines
  // while there are gaps.
  _gapPatch(data, j) {
    if (!this._gapsOn) return null;
    const m = this._seriesMap && this._seriesMap[j];
    if (m && m.band) return null;
    if (this._gapArray() && (!m || m.elem == null || this._gapList().length === 0)) return null;
    const symbol = this._symbols ? this._symbols[j] : undefined;
    const stacked = this._stacked && this._stacked.has(j);
    return { ...this._gapDataPatch(data, symbol), sampling: this._sampling(data, stacked) };
  },

  // Readings a break left on their own get a marker, a circle where the line has none.
  _gapDataPatch(data, symbol) {
    const alone = isolatedPoints(data);
    if (alone.size === 0 || this._lone(data)) {
      // a fixed symbol and size again, replacing the callback set before
      const patch = this._dataPatchOf(data, symbol);
      return { ...patch, symbol: patch.symbol || "emptyCircle", symbolSize: GAP_MARKER_SIZE };
    }
    const marker = symbol && symbol !== "none" ? symbol : "circle";
    // the symbol, not the size, picks the marked readings: ECharts creates no element
    // for "none", but one per point for a zero size
    return {
      data,
      showSymbol: true,
      symbol: (_value, params) => (alone.has(params.dataIndex) ? marker : "none"),
      symbolSize: GAP_MARKER_SIZE,
    };
  },

  // LTTB keeps one null per frame, and the points of a band or a stacked area must
  // stay in line with those of their stack.
  _sampling(data, banded) {
    return banded || hasNull(data) ? "none" : "lttb";
  },
};
