import {
  createTickDriver,
  createVisibilityObserver,
  escHtml,
  formatAxisNumber,
  isDarkTheme,
} from "./common";
import { followCursor, windowOf } from "./follow.mjs";
import { CHART_PALETTE } from "./palette.mjs";
import {
  linePath,
  nearestPoint,
  parseArrayPoints,
  sparkFloorRange,
  sparkRange,
  stepPath,
  valueAt,
} from "./sparkline_svg.mjs";

const SPARK_WINDOW_MS = 10 * 60 * 1000;
const SPARK_MAX_POINTS = 2000;
const HAS_IO = typeof IntersectionObserver !== "undefined";
const SPARK_IO_OPTS = { rootMargin: "200px 0px" };
const SVG_NS = "http://www.w3.org/2000/svg";
const VB_W = 1000;
const VB_H = 100;
const VB_PAD_Y = 6;

const SparkDriver = createTickDriver(3000, (h) => {
  // new readings have moved it along since the last tick, or are about to
  const moved = h._moved || h._frame;
  h._moved = false;
  if (moved) return;
  if (!document.hidden && h._visible && !h.stretch) h._drawSoon();
});

const SparkVisibility = createVisibilityObserver((hook, visible) => {
  hook._visible = visible;
  if (visible) hook._drawSoon();
}, SPARK_IO_OPTS);

// Live trends (`at == nil`) announce readiness in one batched event per tick
// instead of one `pushEventTo` per card, and receive one `live-trends-init` /
// `live-trends-add` event dispatched here by element id.
const liveSparkHooks = new Map();
const readyBatch = new Map();
let readyScheduled = false;

function enqueueReady(hook) {
  readyBatch.set(hook.el.id, hook);
  if (readyScheduled) return;
  readyScheduled = true;
  queueMicrotask(() => {
    readyScheduled = false;
    const byOwner = new Map();
    for (const [id, h] of readyBatch) {
      const key = h.el.closest("[data-phx-session]") || null;
      if (!byOwner.has(key)) byOwner.set(key, { hook: h, ids: [] });
      byOwner.get(key).ids.push(id);
    }
    readyBatch.clear();
    for (const { hook: first, ids } of byOwner.values()) {
      first.pushEvent("live-trends-ready", { ids });
    }
  });
}

if (typeof window !== "undefined") {
  window.addEventListener("phx:live-trends-init", (e) => {
    const histories = e.detail;
    if (!histories || typeof histories !== "object") return;
    for (const [id, history] of Object.entries(histories)) {
      const hook = liveSparkHooks.get(id);
      if (hook) hook._onInit(history);
    }
  });

  window.addEventListener("phx:live-trends-add", (e) => {
    const updates = e.detail;
    if (!updates || typeof updates !== "object") return;
    for (const [id, seriesMap] of Object.entries(updates)) {
      const hook = liveSparkHooks.get(id);
      if (!hook || !seriesMap || typeof seriesMap !== "object") continue;
      for (const [s, p] of Object.entries(seriesMap)) {
        hook._onAdd(s, p);
      }
    }
  });
}

// One shared floating tooltip on <body>, created lazily on first hover so
// unhovered cards cost zero extra DOM nodes or style computations.
let tooltipEl = null;
let tooltipOwner = null;

function showTooltip(owner, html, clientX, clientY) {
  if (!tooltipEl) {
    tooltipEl = document.createElement("div");
    tooltipEl.style.cssText =
      "position:fixed;pointer-events:none;z-index:9999;padding:4px 8px;border-radius:4px;" +
      "font-size:11px;line-height:1.4;border:1px solid;box-shadow:0 2px 8px rgba(0,0,0,.15);" +
      "white-space:nowrap;display:none;";
    document.body.appendChild(tooltipEl);
    window.addEventListener("scroll", () => hideTooltip(tooltipOwner), { passive: true, capture: true });
  }
  const dark = isDarkTheme();
  tooltipEl.style.backgroundColor = dark ? "#1f1f22" : "#ffffff";
  tooltipEl.style.borderColor = dark ? "#333336" : "#d2dee6";
  tooltipEl.style.color = dark ? "#e4e4e7" : "#15252f";
  tooltipEl.innerHTML = html;
  tooltipEl.style.display = "block";
  tooltipOwner = owner;

  const w = tooltipEl.offsetWidth;
  const h = tooltipEl.offsetHeight;
  const left = clientX + 12 + w > window.innerWidth ? Math.max(4, clientX - w - 12) : clientX + 12;
  const top = clientY - h - 8 < 4 ? clientY + 12 : clientY - h - 8;
  tooltipEl.style.left = `${left}px`;
  tooltipEl.style.top = `${top}px`;
}

function hideTooltip(owner) {
  if (!tooltipEl || (owner && tooltipOwner !== owner)) return;
  tooltipEl.style.display = "none";
  tooltipOwner = null;
}

function createSvgElement(tag, attrs) {
  const el = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
  return el;
}

function createSparkSvg(withTarget) {
  const svg = createSvgElement("svg", {
    viewBox: `0 0 ${VB_W} ${VB_H}`,
    preserveAspectRatio: "none",
    class: "block h-full w-full",
  });
  let targetPath = null;
  if (withTarget) {
    targetPath = createSvgElement("path", {
      fill: "none",
      stroke: "var(--sc-muted, #888)",
      "stroke-width": "1",
      "stroke-dasharray": "3 2",
      "vector-effect": "non-scaling-stroke",
    });
    svg.appendChild(targetPath);
  }
  const valuePath = createSvgElement("path", {
    fill: "none",
    stroke: CHART_PALETTE[0],
    "stroke-width": "1.5",
    "vector-effect": "non-scaling-stroke",
  });
  svg.appendChild(valuePath);
  const hairline = createSvgElement("line", {
    x1: "0",
    x2: "0",
    y1: "0",
    y2: String(VB_H),
    stroke: "var(--sc-muted, #888)",
    "stroke-width": "1",
    "stroke-dasharray": "3 2",
    "vector-effect": "non-scaling-stroke",
    style: "display:none",
  });
  svg.appendChild(hairline);
  return { svg, valuePath, targetPath, hairline };
}

function sparkTime(ms) {
  const d = new Date(ms);
  return d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });
}

export const Sparkline = {
  mounted() {
    this.series = { value: [], target: [] };
    this.skew = 0; // node clock minus browser clock, from the newest readings
    this._visible = !HAS_IO;
    this.unit = this.el.dataset.unit || "";
    this.label = this.el.dataset.label || "value"; // the parameter's name
    const lim = (k) =>
      this.el.dataset[k] === undefined || this.el.dataset[k] === "" ? null : Number(this.el.dataset[k]);
    this.limMin = lim("min");
    this.limMax = lim("max");
    this.box = this.el.querySelector("[data-role=chart]");
    this.empty = this.el.querySelector("[data-role=empty]");
    this._batchedReady = this.el.dataset.batchedReady === "true";
    this._dom = null;
    this._xRange = null;

    // of a historical trend: the time it ends at (null: a live one, which ends
    // now), and the longer stretch it moves along
    this.end = null;
    this.stretch = null;
    // from the start: the time may move before the first stretch is here
    this._unfollow = followCursor(this, (at) => this._moveTo(at));

    if (this._batchedReady) {
      liveSparkHooks.set(this.el.id, this);
    } else {
      this.handleEvent(`spark-init-${this.el.id}`, (history) => this._onInit(history));
      this.handleEvent(`spark-add-${this.el.id}`, ({ s, p }) => this._onAdd(s, p));
    }

    this._onPointerMove = (e) => this._hover(e);
    this._onPointerLeave = () => this._leave();
    this.el.addEventListener("pointermove", this._onPointerMove);
    this.el.addEventListener("pointerleave", this._onPointerLeave);

    SparkVisibility.observe(this.el, this);
    SparkDriver.register(this);
    this._announceReady();
  },

  _announceReady() {
    if (this._batchedReady) enqueueReady(this);
    else this.pushEventTo(this.el, "spark-ready", {});
  },

  _onAdd(s, p) {
    if (!this.series[s] || !p || p.length === 0) return;
    this.series[s].push(...p);
    if (this.series[s].length > SPARK_MAX_POINTS) {
      this.series[s] = this.series[s].slice(-SPARK_MAX_POINTS);
    }
    this.skew = p[p.length - 1][0] - Date.now();
    if (this._visible) this._drawSoon();
  },

  _onInit(history) {
    if (typeof history.end === "number") {
      this.stretch = history;
      // `_wanted` stays: a stretch on its way may hold it when this does not
      this._showUntil(this._holds(this._wanted) ? this._wanted : history.end);
      return;
    }
    ["value", "target"].forEach((s) => {
      const hist = history[s] || [];
      const lastT = hist.length ? hist[hist.length - 1][0] : -Infinity;
      // keep live readings that arrived while the history was loading
      this.series[s] = hist.concat(this.series[s].filter((p) => p[0] > lastT));
    });
    if (this._visible) this._drawSoon();
  },

  reconnected() {
    // the page may start over at another time than the one last followed
    this._wanted = undefined;
    // the server side starts over after a reconnect and waits for this
    this._announceReady();
  },

  // Once per frame, whatever arrived in it (mostly value and target of a batch),
  // and not in a hidden tab, where the browser holds the frame back until the
  // tab is shown.
  _drawSoon() {
    if (this._frame) return;
    this._frame = requestAnimationFrame(() => {
      this._frame = null;
      this._moved = true;
      if (this._visible) this.draw();
    });
  },

  _holds(at) {
    if (!this.stretch) return false;
    const { from, to } = this.stretch;
    return at - SPARK_WINDOW_MS >= from && at <= to;
  },

  // Shows the minutes before `at`. Outside the stretch the last ones stay until
  // the server has sent another, which it does by itself.
  _moveTo(at) {
    this._wanted = at;
    if (this._holds(at)) this._showUntil(at);
  },

  _showUntil(at) {
    this.end = at;
    if (this._visible) this._drawSoon();
  },

  destroyed() {
    if (this._batchedReady) {
      if (liveSparkHooks.get(this.el.id) === this) liveSparkHooks.delete(this.el.id);
      if (readyBatch.get(this.el.id) === this) readyBatch.delete(this.el.id);
    }
    this._unfollow && this._unfollow();
    if (this._frame) cancelAnimationFrame(this._frame);
    SparkDriver.unregister(this);
    SparkVisibility.unobserve(this.el);
    this.el.removeEventListener("pointermove", this._onPointerMove);
    this.el.removeEventListener("pointerleave", this._onPointerLeave);
    hideTooltip(this);
    this._dom = null;
  },

  _ensureSvg() {
    if (this._dom) return this._dom;
    const dom = createSparkSvg(true);
    this.box.replaceChildren(dom.svg);
    this._dom = dom;
    return dom;
  },

  _hover(e) {
    if (!this._dom || !this._xRange || this.series.value.length === 0) return;
    const rect = this.box.getBoundingClientRect();
    if (rect.width <= 0) return;
    const frac = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
    const [start, now] = this._xRange;
    const t = start + frac * (now - start);
    const x = String(Math.round(frac * VB_W * 10) / 10);
    this._dom.hairline.setAttribute("x1", x);
    this._dom.hairline.setAttribute("x2", x);
    this._dom.hairline.style.display = "";

    const fmt = (v) => `${formatAxisNumber(v)}${this.unit ? ` ${escHtml(this.unit)}` : ""}`;
    const row = (label, v) =>
      v === null
        ? ""
        : `<div style="display:flex;justify-content:space-between;gap:12px">` +
          `<span style="opacity:.7">${label}</span><b style="font-variant-numeric:tabular-nums">${fmt(v)}</b></div>`;
    const html =
      `<div style="opacity:.7;margin-bottom:2px">${sparkTime(t)}</div>` +
      row(escHtml(this.label), valueAt(this.series.value, t)) +
      row("target", valueAt(this.series.target, t));
    showTooltip(this, html, e.clientX, e.clientY);
  },

  _leave() {
    if (this._dom) this._dom.hairline.style.display = "none";
    hideTooltip(this);
  },

  // drop readings that left the window, but keep the last one before it so
  // the line still starts at the left edge
  _trim(points, cutoff) {
    let i = 0;
    while (i < points.length - 1 && points[i + 1][0] < cutoff) i++;
    return i > 0 ? points.slice(i) : points;
  },

  draw() {
    const now = this.end !== null ? this.end : Date.now() + this.skew;
    const cutoff = now - SPARK_WINDOW_MS;
    ["value", "target"].forEach((s) => {
      this.series[s] = this.stretch
        ? windowOf(this.stretch[s] || [], cutoff, now, (this.stretch.held || []).includes(s))
        : this._trim(this.series[s], cutoff);
    });
    const { value, target } = this.series;

    this.empty.style.display = value.length ? "none" : "";
    this.box.style.visibility = value.length ? "" : "hidden";
    if (value.length === 0) return;

    const dom = this._ensureSvg();
    // x spans 10 minutes, or less while there is less data (fresh node)
    const start = Math.max(cutoff, Math.min(value[0][0], now - 60_000));
    this._xRange = [start, now];

    let lo = Infinity;
    let hi = -Infinity;
    for (let i = 0; i < value.length; i++) {
      const v = value[i][1];
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    for (let i = 0; i < target.length; i++) {
      const v = target[i][1];
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }

    const { min, max } = sparkFloorRange(lo, hi, this.limMin, this.limMax);
    const flat = hi === lo;
    dom.valuePath.setAttribute("d", stepPath(value, start, now, min, max, VB_W, VB_H, VB_PAD_Y));
    dom.valuePath.setAttribute("opacity", flat ? "0.4" : "1");
    dom.targetPath.setAttribute(
      "d",
      target.length ? stepPath(target, start, now, min, max, VB_W, VB_H, VB_PAD_Y) : ""
    );
  },
};

const ArraySparkVisibility = createVisibilityObserver((hook, visible) => {
  hook._visible = visible;
  if (visible && hook._stale) hook._drawSoon();
}, SPARK_IO_OPTS);

export const ArraySpark = {
  mounted() {
    this._visible = !HAS_IO;
    this._stale = true;
    this._frame = null;
    this._dom = null;
    this._points = [];
    this._maxX = 1;
    this.box = this.el.querySelector("[data-role=chart]") || this.el;

    this._onPointerMove = (e) => this._hover(e);
    this._onPointerLeave = () => this._leave();
    this.el.addEventListener("pointermove", this._onPointerMove);
    this.el.addEventListener("pointerleave", this._onPointerLeave);

    ArraySparkVisibility.observe(this.el, this);
    if (this._visible) this._drawSoon();
  },

  _drawSoon() {
    if (this._frame) return;
    this._frame = requestAnimationFrame(() => {
      this._frame = null;
      if (this._visible && this._stale) this.draw();
    });
  },

  // the server patched data-points with a new reading
  updated() {
    this._stale = true;
    if (this._visible) this._drawSoon();
  },

  destroyed() {
    if (this._frame) cancelAnimationFrame(this._frame);
    ArraySparkVisibility.unobserve(this.el);
    this.el.removeEventListener("pointermove", this._onPointerMove);
    this.el.removeEventListener("pointerleave", this._onPointerLeave);
    hideTooltip(this);
    this._dom = null;
  },

  _ensureSvg() {
    if (this._dom) return this._dom;
    const dom = createSparkSvg(false);
    this.box.replaceChildren(dom.svg);
    this._dom = dom;
    return dom;
  },

  _hover(e) {
    if (!this._dom || this._points.length === 0) return;
    const rect = this.box.getBoundingClientRect();
    if (rect.width <= 0) return;
    const frac = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
    const pt = nearestPoint(this._points, frac * this._maxX);
    if (!pt) return;
    const x = String(Math.round((pt[0] / this._maxX) * VB_W * 10) / 10);
    this._dom.hairline.setAttribute("x1", x);
    this._dom.hairline.setAttribute("x2", x);
    this._dom.hairline.style.display = "";

    const unit = this.el.dataset.unit;
    const html = `<span style="opacity:.7">[${pt[0]}]</span> <b style="font-variant-numeric:tabular-nums">${formatAxisNumber(pt[1])}${unit ? ` ${escHtml(unit)}` : ""}</b>`;
    showTooltip(this, html, e.clientX, e.clientY);
  },

  _leave() {
    if (this._dom) this._dom.hairline.style.display = "none";
    hideTooltip(this);
  },

  draw() {
    const points = parseArrayPoints(this.el.dataset.points);
    this._points = points;
    if (points.length === 0) return;
    const dom = this._ensureSvg();
    this._stale = false;

    let lo = Infinity;
    let hi = -Infinity;
    for (let i = 0; i < points.length; i++) {
      const v = points[i][1];
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    const n = Number(this.el.dataset.n) || points.length;
    const maxX = Math.max(n - 1, 1);
    this._maxX = maxX;
    const { min, max } = sparkRange(lo, hi);

    dom.valuePath.setAttribute("d", linePath(points, 0, maxX, min, max, VB_W, VB_H, VB_PAD_Y));
    dom.valuePath.setAttribute("opacity", hi === lo ? "0.4" : "1");
  },
};
