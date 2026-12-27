import assert from "node:assert/strict";
import { test } from "node:test";
import { bestLayout, bestScale, LEAST } from "./fit_page.mjs";

const fixed = (height) => (scale) => height * scale;

test("a page that fits is not shrunk", () => {
  assert.deepEqual(bestScale(fixed(800), 800), { scale: 1, tall: false, fits: true, failed: null });
  assert.equal(bestScale(fixed(802), 800).scale, 1);
});

test("a higher one is, by as little as it takes", () => {
  assert.deepEqual(bestScale(fixed(1000), 800), { scale: 0.8, tall: true, fits: true, failed: null });
});

test("panels that move side by side need less", () => {
  // two rows of 600, one once laid out 1.1 times as wide
  const height = (scale) => (scale <= 0.9 ? 600 : 1200) * scale;
  assert.equal(bestScale(height, 800).scale, 0.9);
});

test("not smaller than can be read: it scrolls", () => {
  assert.deepEqual(bestScale(fixed(5000), 800), { scale: LEAST, tall: true, fits: false, failed: 2500 });
});

test("every percent is tried before a page scrolls, and not at each value after that", () => {
  assert.equal(bestScale(fixed(1550), 800).scale, 0.51);
  let layouts = 0;
  const tooHigh = (scale) => (layouts++, 5000 * scale);
  bestScale(tooHigh, 800);
  assert.ok(layouts > 50);
  layouts = 0;
  assert.deepEqual(bestScale(tooHigh, 800, true, LEAST, 2500), { scale: LEAST, tall: true, fits: false, failed: 2500 });
  assert.ok(layouts < 15);
  // nor when it nearly fits now and then
  let was = null;
  const counts = [1210, 1190, 1210, 1190, 1210].map((height) => {
    layouts = 0;
    was = bestLayout(({ scale, columns }) => (layouts++, (columns ? 9000 : height) * scale), 600, true, was);
    return layouts;
  });
  assert.ok(counts[0] > 50);
  assert.ok(counts.slice(1).every((n) => n < 30), String(counts));
  // but once the page is lower
  layouts = 0;
  bestScale(tooHigh, 800, true, LEAST, 2600);
  assert.ok(layouts > 50);
});

test("at 100 % it is only said to be too high", () => {
  assert.deepEqual(bestScale(fixed(1000), 800, false), { scale: 1, tall: true, fits: false, failed: null });
});

test("a scale is kept while a larger one gains little, and left when it does not fit", () => {
  assert.equal(bestScale(fixed(1000), 800, true, 0.78).scale, 0.78);
  // with a line to spare
  assert.equal(bestScale(fixed(1000), 800, true, 0.7).scale, 0.77);
  assert.equal(bestScale(fixed(1000), 800, true, 0.82).scale, 0.8);
});

test("a larger scale is found above some that do not fit", () => {
  // a panel wraps to a second row again below 0.7
  const height = (scale) => (scale <= 0.9 && scale > 0.7 ? 900 : 1500) * scale;
  assert.equal(bestScale(height, 800).scale, 0.89);
});

// `count` panels of 300 px with a plot of 200 px in it, in rows, `most` side by side
const panels = (count, most) => ({ columns, scale, grow }) =>
  Math.ceil(count / Math.min(columns ?? Infinity, Math.floor(most / scale))) * (100 + 200 * grow) * scale;

test("panels are in as few columns as fit", () => {
  assert.equal(bestLayout(panels(4, 5), 650).columns, 2);
  assert.equal(bestLayout(panels(5, 5), 650).columns, 3);
  assert.equal(bestLayout(panels(4, 5), 350).columns, 4);
});

test("plots take the height that is left, up to a limit", () => {
  // two rows of 100 + 200 × 1.5
  assert.equal(bestLayout(panels(4, 5), 800).grow, 1.5);
  assert.equal(bestLayout(panels(4, 5), 5000).grow, 3);
  // beside a panel that is higher anyway, too, and whatever that does
  let was = null;
  for (const height of [690, 710, 690, 710]) {
    was = bestLayout(({ grow }) => Math.max(height, 100 + 200 * grow), 800, true, was);
    assert.equal(was.grow, 3);
  }
});

test("plots are a little lower where that saves a column", () => {
  // two rows of 300 do not fit, two of 100 + 200 × 0.9 do
  const { columns, grow } = bestLayout(panels(4, 5), 565);
  assert.deepEqual([columns, grow], [2, 0.9]);
});

test("a page that is too high in any number of columns is shown smaller", () => {
  const { columns, scale, fits } = bestLayout(panels(8, 2), 700);
  assert.equal(columns, null);
  assert.ok(fits && scale < 1);
  assert.deepEqual(bestLayout(panels(8, 2), 700, false), { columns: null, scale: 1, grow: 1, tall: true, fits: false, failed: null });
});

test("values that take a line more and less do not move the panels", () => {
  const was = { columns: 3, scale: 1, grow: 1 };
  assert.equal(bestLayout(panels(4, 5), 545, true, was).columns, 3);
  assert.equal(bestLayout(panels(4, 5), 565, true, was).columns, 2);
  assert.equal(bestLayout(panels(4, 5), 545).columns, 2);
});

test("a scale that fits between the coarse steps is found before a page scrolls", () => {
  // panels of 26rem in a window of 915 px: at some scales one row less
  const heights = [150, 150, 150, 500, 500, 150];
  const heightAt = (scale) => {
    const columns = Math.max(1, Math.floor((915 / scale + 12) / (416 + 12)));
    let sum = -12;
    for (let i = 0; i < heights.length; i += columns) sum += Math.max(...heights.slice(i, i + columns)) + 12;
    return sum * scale;
  };
  const found = bestScale(heightAt, 360);
  assert.equal(found.fits, true);
  assert.ok(heightAt(found.scale) <= 362);
});

test("a value that takes a line more and less does not move the page", () => {
  // between the natural size and a smaller one
  let was = null;
  const scales = [600, 612, 600, 612, 600].map((height) => {
    was = bestLayout(({ scale, columns }) => (columns ? 900 : height) * scale, 600, true, was);
    return was.scale;
  });
  assert.deepEqual(scales.slice(1), Array(4).fill(scales[1]));

  // between two smaller ones
  const settles = (heights, layoutAt, key) => {
    let last = null;
    const found = heights.map((height) => (last = bestLayout(layoutAt(height), 600, true, last))[key]);
    assert.deepEqual(found.slice(1), Array(found.length - 1).fill(found[1]));
  };
  settles([620, 640, 620, 640, 620], (height) => ({ scale, columns }) => (columns ? 900 : height) * scale, "scale");
  settles([1190, 1210, 1190, 1210], (height) => ({ scale, columns }) => (columns ? 9000 : height) * scale, "scale");
  // and between two heights of a plot
  settles([380, 400, 380, 400, 380], (height) => ({ grow }) => height + 200 * grow, "grow");

  // and between two and three columns
  was = null;
  const columns = [585, 605, 585, 605, 585].map((height) => {
    was = bestLayout(({ columns }) => (columns === 2 ? height : 400), 600, true, was);
    return was.columns;
  });
  assert.deepEqual(columns.slice(1), Array(4).fill(3));

  // with room for more than a line it goes back
  was = bestLayout(({ columns }) => (columns === 2 ? 560 : 400), 600, true, was);
  assert.equal(was.columns, 2);
});
