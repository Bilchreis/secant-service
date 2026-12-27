// How much smaller a page of a system view is shown to fit the window.

// smaller cannot be read: such a page scrolls
export const LEAST = 0.5;
const COARSE = 5;
// a scale is kept while the largest possible one is hardly larger, so that a
// value that takes a line more and less does not make the page pulse
const KEEP = 0.03;
// a drawing fitted by CSS is a rounded pixel off
const TOLERANCE = 2;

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
  if (fitsAt(1)) return { scale: 1, tall: false, fits: true };
  if (!shrink) return { scale: 1, tall: true, fits: false };

  // from the top, as one that fits may have some below it that do not: coarse,
  // then the steps that were passed over; whole percents, as sums are not exact
  let percent = 100;
  do percent -= COARSE;
  while (percent > LEAST * 100 && !fitsAt(percent / 100));
  if (percent === LEAST * 100 && !fitsAt(LEAST)) return { scale: LEAST, tall: true, fits: false };
  const passed = percent + COARSE;
  while (percent + 1 < passed && fitsAt((percent + 1) / 100)) percent += 1;

  const scale = percent / 100;
  const keep = was < scale && scale - was < KEEP && fitsAt(was);
  return { scale: keep ? was : scale, tall: true, fits: true };
}
