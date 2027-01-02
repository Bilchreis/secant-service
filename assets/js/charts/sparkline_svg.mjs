// Pure geometry and lookup helpers for the lightweight SVG Sparkline and
// ArraySpark renderers.

const SPARK_SPAN_OF_LIMITS = 0.02;
const SPARK_SPAN_OF_VALUE = 0.01;

// y range from the data; a flat line sits in the middle
export function sparkRange(lo, hi) {
  const pad = hi === lo ? Math.abs(lo) * 0.1 || 1 : 0;
  return { min: lo - pad, max: hi + pad };
}

// Smallest y span a card trend shows: 2 % of the datainfo range, or 1 % of
// the reading's size when the range is unknown. Changes smaller than that
// (usually noise) stay small instead of being zoomed to full height.
export function sparkFloorRange(lo, hi, limMin, limMax) {
  const hasLimits = limMin !== null && limMax !== null && limMax > limMin;
  const floor = hasLimits
    ? (limMax - limMin) * SPARK_SPAN_OF_LIMITS
    : Math.max(Math.abs(lo), Math.abs(hi)) * SPARK_SPAN_OF_VALUE;
  if (!(floor > 0) || hi - lo >= floor) return sparkRange(lo, hi);

  // widen around the data, but stay inside the limits so a reading resting
  // at a bound (e.g. 0 flow) draws along the edge, not mid-card
  let min = (lo + hi - floor) / 2;
  let max = min + floor;
  if (limMin !== null && min < limMin && lo >= limMin) {
    min = limMin;
    max = limMin + floor;
  } else if (limMax !== null && max > limMax && hi <= limMax) {
    max = limMax;
    min = limMax - floor;
  }
  return { min, max };
}

const fmt = (n) => Math.round(n * 10) / 10;

// Builds a step-end SVG path ("M x0 y0 H x1 V y1 ...") inside [0..width] x [padY..height-padY],
// holding the last point horizontally to `xMax`.
export function stepPath(points, xMin, xMax, yMin, yMax, width = 1000, height = 100, padY = 6) {
  if (!points || points.length === 0) return "";
  const xSpan = xMax - xMin;
  const ySpan = yMax - yMin;
  const innerH = height - padY * 2;
  const mapX = (x) => (xSpan > 0 ? fmt(Math.max(0, Math.min(width, ((x - xMin) / xSpan) * width))) : 0);
  const mapY = (y) => (ySpan > 0 ? fmt(padY + ((yMax - y) / ySpan) * innerH) : fmt(height / 2));

  let x0 = mapX(points[0][0]);
  let y0 = mapY(points[0][1]);
  const parts = [`M${x0} ${y0}`];
  let prevX = x0;
  let prevY = y0;

  for (let i = 1; i < points.length; i++) {
    const x = mapX(points[i][0]);
    const y = mapY(points[i][1]);
    if (x !== prevX) {
      parts.push(`H${x}`);
      prevX = x;
    }
    if (y !== prevY) {
      parts.push(`V${y}`);
      prevY = y;
    }
  }
  const endX = mapX(xMax);
  if (endX > prevX) parts.push(`H${endX}`);
  return parts.join("");
}

// Builds a straight-segment SVG path ("M x0 y0 L x1 y1 ...") for array waveforms.
export function linePath(points, xMin, xMax, yMin, yMax, width = 1000, height = 100, padY = 6) {
  if (!points || points.length === 0) return "";
  const xSpan = xMax - xMin;
  const ySpan = yMax - yMin;
  const innerH = height - padY * 2;
  const mapX = (x) => (xSpan > 0 ? fmt(((x - xMin) / xSpan) * width) : 0);
  const mapY = (y) => (ySpan > 0 ? fmt(padY + ((yMax - y) / ySpan) * innerH) : fmt(height / 2));

  const parts = new Array(points.length);
  for (let i = 0; i < points.length; i++) {
    const x = mapX(points[i][0]);
    const y = mapY(points[i][1]);
    parts[i] = i === 0 ? `M${x} ${y}` : `L${x} ${y}`;
  }
  return parts.join("");
}

// Latest point with timestamp <= t (for step-end held tooltip readout).
export function valueAt(points, t) {
  let lo = 0;
  let hi = points.length - 1;
  if (hi < 0 || points[0][0] > t) return null;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (points[mid][0] <= t) lo = mid;
    else hi = mid - 1;
  }
  return points[lo][1];
}

// Nearest point by x coordinate (for array sparkline hover readout).
export function nearestPoint(points, x) {
  if (!points || points.length === 0) return null;
  let lo = 0;
  let hi = points.length - 1;
  if (x <= points[0][0]) return points[0];
  if (x >= points[hi][0]) return points[hi];
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (points[mid][0] < x) lo = mid + 1;
    else hi = mid;
  }
  const right = points[lo];
  const left = points[lo - 1];
  return Math.abs(x - left[0]) <= Math.abs(right[0] - x) ? left : right;
}

// Accepts either [[index, value], ...] or compact [v0, v1, ...].
export function parseArrayPoints(raw) {
  if (!raw) return [];
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch (_e) {
    return [];
  }
  if (!Array.isArray(parsed) || parsed.length === 0) return [];
  if (Array.isArray(parsed[0])) return parsed;
  return parsed.map((v, i) => [i, v]);
}
