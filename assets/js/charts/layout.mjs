// Layout helpers for multi-grid plots.

const px = (v, height) =>
  typeof v === "number" ? v : typeof v === "string" && v.endsWith("%") ? (parseFloat(v) / 100) * height : null;

// Compresses stacked grids by `room` pixels to make space for a bottom slider.
export function sliderGrids(grids, height, room) {
  const placed = grids.map((g) => ({ top: px(g && g.top, height), height: px(g && g.height, height) }));
  if (placed.length === 0 || placed.some((g) => g.top == null || g.height == null)) return null;
  const top = Math.min(...placed.map((g) => g.top));
  const span = Math.max(...placed.map((g) => g.top + g.height)) - top;
  if (!(span > room)) return null;
  const k = (span - room) / span;
  return grids.map((g, i) => ({
    ...g,
    top: Math.round(top + (placed[i].top - top) * k),
    height: Math.round(placed[i].height * k),
  }));
}

// Panels on top of each other in pixels, `bottom` above the end of the chart
// they were placed for, in one that is `height` high: the panels get higher or
// lower, the space between them stays. null where they fit as they are.
export function stretchGrids(grids, height, bottom = 40) {
  if (!Array.isArray(grids) || !grids.length) return null;
  if (grids.some((g) => typeof g?.top !== "number" || typeof g.height !== "number")) return null;
  const last = grids[grids.length - 1];
  const extra = height - bottom - (last.top + last.height);
  const high = grids.reduce((sum, g) => sum + g.height, 0);
  const k = (high + extra) / high;
  if (!extra || !(k > 0)) return null;
  let moved = 0;
  return grids.map((g) => {
    const placed = { ...g, top: Math.round(g.top + moved), height: Math.round(g.height * k) };
    moved += g.height * (k - 1);
    return placed;
  });
}

// Shared [first, max(last, now)] extent across a live multi-grid plot's buffers.
export function sharedExtent(buffers, pointTs, now) {
  let first = Infinity;
  let last = -Infinity;
  buffers.forEach((d) => {
    if (!d || !d.length) return;
    first = Math.min(first, pointTs(d[0]));
    last = Math.max(last, pointTs(d[d.length - 1]));
  });
  return first === Infinity ? null : [first, Math.max(last, now)];
}

// Whether a time window `{ xMin, xMax }` differs from the one `drawn` before by
// a pixel or more on a chart `width` pixels wide.
export function movedAPixel(drawn, { xMin, xMax }, width) {
  if (!drawn || drawn.xMin == null || xMin == null || !(width > 0)) return true;
  const pixel = (xMax - xMin) / width;
  return Math.abs(xMin - drawn.xMin) >= pixel || Math.abs(xMax - drawn.xMax) >= pixel;
}

// Colour scales with the part that was chosen with their handles on the chart
// `shown` before, and the scale it is a part of, which readings may have
// widened. One with all of its scale follows the readings.
export function keepRanges(visualMap, shown) {
  if (!visualMap || !Array.isArray(shown)) return visualMap;
  const keep = (vm, i) => {
    const { range, min, max } = shown[i] || {};
    const part = Array.isArray(range) && (range[0] > min || range[1] < max);
    return part ? { ...vm, min, max, range: [...range] } : vm;
  };
  return Array.isArray(visualMap) ? visualMap.map(keep) : keep(visualMap, 0);
}

// Restricts an unscoped heatmap visualMap to series 0 so appended gap or
// cursor series are not coloured by it.
export function scopeVisualMap(visualMap) {
  if (!visualMap) return visualMap;
  const scope = (vm) => (vm && vm.seriesIndex == null ? { ...vm, seriesIndex: 0 } : vm);
  return Array.isArray(visualMap) ? visualMap.map(scope) : scope(visualMap);
}
