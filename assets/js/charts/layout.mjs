// Layout of multi-grid plots (struct fields, a custom plot's panels).

// A grid position (`top` or `height`) in pixels of a chart `height` high:
// a number is pixels, "12.5%" a share of the height
const px = (v, height) =>
  typeof v === "number" ? v : typeof v === "string" && v.endsWith("%") ? (parseFloat(v) / 100) * height : null;

// The grids of a chart `height` pixels high squeezed up by `room` pixels,
// for the time range slider under the lowest time axis: each keeps its
// share of the room the grids take from the first one's top on. null when
// a grid is placed otherwise (by `bottom`), or there is not enough room.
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

// The time extent [min, max] the time axes of a live multi-grid plot share
// while it shows every reading ("all"): from the first reading in any of
// `buffers` to `now`, or to the latest reading when the node's clock is
// ahead. null without readings.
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

// Restricts an unscoped heatmap visualMap to series 0 so appended gap or
// cursor series are not coloured by it.
export function scopeVisualMap(visualMap) {
  if (!visualMap) return visualMap;
  const scope = (vm) => (vm && vm.seriesIndex == null ? { ...vm, seriesIndex: 0 } : vm);
  return Array.isArray(visualMap) ? visualMap.map(scope) : scope(visualMap);
}
