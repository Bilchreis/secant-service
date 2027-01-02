// The interval of the session bar (SecantServiceWeb.SessionInterval.Bar) moved,
// resized, typed in and set by presets, always kept inside the session. Times are
// Unix milliseconds.
import { pad } from "./time.mjs";

const clampTo = (v, lo, hi) => Math.min(hi, Math.max(lo, v));

/** `from`..`from + width` shifted into the session, cut to it when wider. */
export function place(from, width, start, end) {
  const w = Math.min(Math.max(width, 0), end - start);
  const f = clampTo(from, start, end - w);
  return { from: Math.round(f), to: Math.round(f + w) };
}

export function isWhole(from, to, start, end) {
  return !(from > start) && !(to < end);
}

export function moveBrush(from, to, delta, start, end) {
  return place(from + delta, to - from, start, end);
}

/** One edge ("from" or "to") moved to `t`, at least `minWidth` from the other. */
export function resizeBrush(from, to, edge, t, start, end, minWidth = 1000) {
  const min = Math.min(minWidth, end - start);
  if (edge === "from") {
    const f = clampTo(t, start, Math.max(start, to - min));
    return { from: Math.round(f), to: Math.round(Math.max(to, f + min)) };
  }
  const e = clampTo(t, Math.min(end, from + min), end);
  return { from: Math.round(Math.min(from, e - min)), to: Math.round(e) };
}

export function centreAt(t, width, start, end) {
  return place(t - width / 2, width, start, end);
}

/**
 * `t` typed as the start: up to the end, or, at or after the end, keeping the
 * width from `t` on. null (empty or invalid) changes nothing.
 */
export function pickStart(t, from, to, start, end) {
  if (t === null || !Number.isFinite(t)) return { from, to };
  const f = clampTo(t, start, end);
  if (f < to) return { from: Math.round(f), to };
  return place(f, to - from, start, end);
}

/** `t` typed as the end, like `pickStart`. */
export function pickEnd(t, from, to, start, end) {
  if (t === null || !Number.isFinite(t)) return { from, to };
  const e = clampTo(t, start, end);
  if (e > from) return { from, to: Math.round(e) };
  return place(e - (to - from), to - from, start, end);
}

/**
 * The interval for a preset `width` (null: the whole session). A system view
 * centres on its chosen time `at`; the history view keeps the interval's
 * centre, but from the whole session takes the last `width` of it.
 */
export function presetInterval(width, { mode, at, from, to, start, end }) {
  if (width === null) return { from: start, to: end };
  if (mode === "system") return centreAt(at, width, start, end);
  if (isWhole(from, to, start, end)) return place(end - width, width, start, end);
  return centreAt((from + to) / 2, width, start, end);
}

/** `{left, width}` in percent of the track. */
export function brushLayout(from, to, start, end) {
  if (!(end > start)) return { left: 0, width: 100 };
  const left = ((clampTo(from, start, end) - start) / (end - start)) * 100;
  const right = ((clampTo(to, start, end) - start) / (end - start)) * 100;
  return { left, width: right - left };
}

/** `ms` as a datetime-local value, to the second, in the browser's time zone. */
export function toLocalInput(ms) {
  const d = new Date(ms);
  return (
    `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` +
    `T${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`
  );
}

/** The Unix ms of a datetime-local value in the browser's time zone; null if invalid. */
export function fromLocalInput(text) {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?$/.exec(text || "");
  if (!m) return null;
  const [y, mo, d, h, mi, s = "0", frac = "0"] = m.slice(1);
  const date = new Date(+y, +mo - 1, +d, +h, +mi, +s, +frac.padEnd(3, "0"));
  // reject rollovers such as 2026-02-31
  if (date.getMonth() !== +mo - 1 || date.getDate() !== +d || date.getHours() !== +h) return null;
  return date.getTime();
}
