// How a page of a system view is laid out to fill the window, and not more.

// smaller cannot be read: such a page scrolls
export const LEAST = 0.5;
const COARSE = 5;
// a drawing fitted by CSS is a rounded pixel off
const TOLERANCE = 2;
// larger, in fewer columns or with higher plots than so far only with room for
// a line to spare: values must not move the page back and forth
const SPARE = 24;

/**
 * The largest scale, of 1 at most, at which a page fits into `room` pixels.
 * `heightAt(scale)` is its height as shown at a scale; it need not grow evenly,
 * as a page is laid out wider at a smaller scale. `was` is the scale so far.
 *
 * Each scale tried is a layout of the page, of 10 ms and more: so steps of 5 %,
 * which may pass over a larger one that fits, and every percent only before a
 * page scrolls. `failed` is its height at the least scale when that last found
 * none, or null: it is not tried again, at each value, before the page is lower
 * than that by a line.
 *
 * Returns `{scale, tall, fits, failed}`: whether the page is too high at scale
 * 1, and whether it fits at `scale`. Without `shrink` the scale is 1.
 */
export function bestScale(heightAt, room, shrink = true, was = 1, failed = null) {
  const fitsAt = (scale, spare = -TOLERANCE) => heightAt(scale) <= room - spare;
  const kept = shrink && was < 1 && fitsAt(was);
  const spare = kept ? SPARE : -TOLERANCE;
  if (fitsAt(1, spare)) return { scale: 1, tall: false, fits: true, failed };
  if (!shrink) return { scale: 1, tall: true, fits: false, failed };

  // whole percents, as sums are not exact
  const fits = (percent) => fitsAt(percent / 100, spare);
  const least = LEAST * 100;
  // from the top, as one that fits may have some below it that do not
  let percent = 100 - COARSE;
  while (percent > least && !fits(percent)) percent -= COARSE;
  if (kept && percent / 100 <= was) return { scale: was, tall: true, fits: true, failed };
  if (percent > least || fits(least)) {
    const passed = percent + COARSE;
    while (percent + 1 < passed && fits(percent + 1)) percent += 1;
    return { scale: percent / 100, tall: true, fits: true, failed };
  }
  const height = heightAt(LEAST);
  if (failed === null || height < failed - SPARE) {
    percent = 99;
    while (percent > least && !fits(percent)) percent -= 1;
    failed = percent > least ? null : height;
  }
  return { scale: percent / 100, tall: true, fits: percent > least, failed };
}

// columns of the panels, fewer first, and how high plots are: up to three
// times what they ask for, and a little less where that saves a column
const COLUMNS = [2, 3, 4, 5, 6];
const LOWEST = 0.85;
const GROW = 3;
const GROW_STEP = 0.05;

/**
 * The layout of a page in `room` pixels: `{columns, scale, grow, tall, fits, failed}`.
 * `heightAt({columns, scale, grow})` is its height as shown. `columns` is the
 * most that panels are put side by side, null for as many as there is width
 * for.
 *
 * At its natural size it has as few columns as fit, so that the panels fill
 * the height; one that is too high for that has as many as there is width for
 * and is shown smaller (`bestScale`). What height is left goes to the plots.
 * `was` is the layout so far; its `failed` holds for one size of the window.
 */
export function bestLayout(heightAt, room, shrink = true, was = null) {
  const at = (layout) => heightAt({ columns: null, scale: 1, grow: 1, ...layout });
  const spare = (columns) => (was && (was.columns ?? Infinity) > columns ? SPARE : -TOLERANCE);
  const columns = COLUMNS.find((n) => at({ columns: n, grow: LOWEST }) <= room - spare(n)) ?? null;

  const failed = was?.failed ?? null;
  const best = columns
    ? { scale: 1, tall: false, fits: true, failed }
    : bestScale((s) => at({ scale: s }), room, shrink, was?.scale, failed);
  const { scale, fits } = best;
  const least = columns ? LOWEST : 1;
  const layout = { columns, grow: least, ...best };
  if (!fits) return layout;

  // also where it makes no row higher, beside a higher panel or without plots
  const highest = at({ ...layout, grow: GROW });
  const kept = was && was.columns === columns && was.scale === scale && at({ ...layout, grow: was.grow }) <= room;
  const limit = kept ? room - SPARE : room;
  if (highest <= limit) return { ...layout, grow: GROW };
  let low = 0;
  let high = Math.round((GROW - least) / GROW_STEP);
  const grown = (steps) => Math.round((least + steps * GROW_STEP) * 100) / 100;
  while (high - low > 1) {
    const middle = Math.floor((low + high) / 2);
    if (at({ ...layout, grow: grown(middle) }) <= limit) low = middle;
    else high = middle;
  }
  return { ...layout, grow: kept ? Math.max(was.grow, grown(low)) : grown(low) };
}
