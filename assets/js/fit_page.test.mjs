import assert from "node:assert/strict";
import { test } from "node:test";
import { bestScale, LEAST } from "./fit_page.mjs";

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
