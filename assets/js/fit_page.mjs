// How a page of a system view is laid out to fill the window, and not more.

// smaller cannot be read: such a page scrolls
export const LEAST = 0.5;
const COARSE = 5;
// a scale is kept while the largest possible one is hardly larger, so that a
// value that takes a line more and less does not make the page pulse
const KEEP = 0.03;
// a drawing fitted by CSS is a rounded pixel off
const TOLERANCE = 2;
// back to the natural size, to fewer columns than so far or to higher plots
// only with room for a line to spare: values must not move the page back and
// forth
const SPARE = 24;

/**
 * The largest scale, of 1 at most, at which a page fits into `room` pixels.
 * `heightAt(scale)` is its height as shown at a scale; it need not grow evenly,
 * as a page is laid out wider at a smaller scale. `was` is the scale so far.
 *
 * Returns `{scale, tall, fits}`: whether the page is too high at scale 1, and
 * whether it fits at `scale`. Without `shrink` the scale is 1.
 */
export function bestScale(heightAt, room, shrink = true, was = 1) {
  const fitsAt = (scale) => heightAt(scale) <= room + TOLERANCE;
  if (heightAt(1) <= room + (shrink && was < 1 ? -SPARE : TOLERANCE)) return { scale: 1, tall: false, fits: true };
  if (!shrink) return { scale: 1, tall: true, fits: false };

  // from the top, as one that fits may have some below it that do not: coarse,
  // then the steps that were passed over, all of them before a page scrolls;
  // whole percents, as sums are not exact
  let percent = 100;
  do percent -= COARSE;
  while (percent > LEAST * 100 && !fitsAt(percent / 100));
  if (percent === LEAST * 100 && !fitsAt(LEAST)) {
    percent = 99;
    while (percent > LEAST * 100 && !fitsAt(percent / 100)) percent -= 1;
    const scale = percent / 100;
    return { scale, tall: true, fits: scale > LEAST };
  }
  const passed = percent + COARSE;
  while (percent + 1 < passed && fitsAt((percent + 1) / 100)) percent += 1;

  const scale = percent / 100;
  const keep = was < scale && scale - was < KEEP && fitsAt(was);
  return { scale: keep ? was : scale, tall: true, fits: true };
}

// columns of the panels, fewer first, and how high plots are: up to three
// times what they ask for, and a little less where that saves a column
const COLUMNS = [2, 3, 4, 5, 6];
const LOWEST = 0.85;
const GROW = 3;
const GROW_STEP = 0.05;
const GROW_KEEP = 0.1;

/**
 * The layout of a page in `room` pixels: `{columns, scale, grow, tall, fits}`.
 * `heightAt({columns, scale, grow})` is its height as shown. `columns` is the
 * most that panels are put side by side, null for as many as there is width
 * for.
 *
 * At its natural size it has as few columns as fit, so that the panels fill
 * the height; one that is too high for that has as many as there is width for
 * and is shown smaller (`bestScale`). What height is left goes to the plots.
 * `was` is the layout so far.
 */
export function bestLayout(heightAt, room, shrink = true, was = null) {
  const at = (layout) => heightAt({ columns: null, scale: 1, grow: 1, ...layout });
  const spare = (columns) => (was && (was.columns ?? Infinity) > columns ? SPARE : -TOLERANCE);
  const columns = COLUMNS.find((n) => at({ columns: n, grow: LOWEST }) <= room - spare(n)) ?? null;

  const { scale, tall, fits } = columns
    ? { scale: 1, tall: false, fits: true }
    : bestScale((s) => at({ scale: s }), room, shrink, was?.scale);
  const least = columns ? LOWEST : 1;
  const layout = { columns, scale, grow: least, tall, fits };
  if (!fits) return layout;

  // without plots nothing grows
  const highest = at({ ...layout, grow: GROW });
  if (highest <= at(layout)) return { ...layout, grow: 1 };
  if (highest <= room) return { ...layout, grow: GROW };
  let low = 0;
  let high = Math.round((GROW - least) / GROW_STEP);
  const grown = (steps) => Math.round((least + steps * GROW_STEP) * 100) / 100;
  while (high - low > 1) {
    const middle = Math.floor((low + high) / 2);
    if (at({ ...layout, grow: grown(middle) }) <= room) low = middle;
    else high = middle;
  }
  const grow = grown(low);
  const same = was && was.columns === columns && was.scale === scale;
  const keep = same && was.grow < grow && grow - was.grow < GROW_KEEP;
  return { ...layout, grow: keep ? was.grow : grow };
}
