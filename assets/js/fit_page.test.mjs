import assert from "node:assert/strict";
import { test } from "node:test";
import { bestLayout, bestScale, LEAST } from "./fit_page.mjs";

const fixed = (height) => (scale) => height * scale;

test("a page that fits is not shrunk", () => {
  assert.deepEqual(bestScale(fixed(800), 800), { scale: 1, tall: false, fits: true });
  assert.equal(bestScale(fixed(802), 800).scale, 1);
});

test("a higher one is, by as little as it takes", () => {
  assert.deepEqual(bestScale(fixed(1000), 800), { scale: 0.8, tall: true, fits: true });
});

test("panels that move side by side need less", () => {
  // two rows of 600, one once laid out 1.1 times as wide
  const height = (scale) => (scale <= 0.9 ? 600 : 1200) * scale;
  assert.equal(bestScale(height, 800).scale, 0.9);
});

test("not smaller than can be read: it scrolls", () => {
  assert.deepEqual(bestScale(fixed(5000), 800), { scale: LEAST, tall: true, fits: false });
});

test("at 100 % it is only said to be too high", () => {
  assert.deepEqual(bestScale(fixed(1000), 800, false), { scale: 1, tall: true, fits: false });
});

test("a scale is kept while a larger one gains little, and left when it does not fit", () => {
  assert.equal(bestScale(fixed(1000), 800, true, 0.78).scale, 0.78);
  assert.equal(bestScale(fixed(1000), 800, true, 0.7).scale, 0.8);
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
  assert.equal(bestLayout(() => 300, 800).grow, 1);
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
  assert.deepEqual(bestLayout(panels(8, 2), 700, false), { columns: null, scale: 1, grow: 1, tall: true, fits: false });
});

test("values that take a line more and less do not move the panels", () => {
  const was = { columns: 3, scale: 1, grow: 1 };
  assert.equal(bestLayout(panels(4, 5), 545, true, was).columns, 3);
  assert.equal(bestLayout(panels(4, 5), 560, true, was).columns, 2);
  assert.equal(bestLayout(panels(4, 5), 545).columns, 2);
});
