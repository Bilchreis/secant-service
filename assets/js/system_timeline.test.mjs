// node --test assets/js/system_timeline.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

import { fractionAt, gapLayout, inGap, keyStep, timeAt, timeAtPointer } from "./system_timeline.mjs";

test("position and time map onto each other", () => {
  assert.equal(fractionAt(150, 100, 200), 0.5);
  assert.equal(fractionAt(50, 100, 200), 0);
  assert.equal(fractionAt(250, 100, 200), 1);
  assert.equal(timeAt(0.5, 100, 200), 150);
  assert.equal(timeAt(2, 100, 200), 200);
  assert.equal(timeAtPointer(60, 10, 100, 0, 1000), 500);
  // an empty range is all end
  assert.equal(fractionAt(5, 100, 100), 1);
});

test("keyboard steps", () => {
  assert.equal(keyStep("ArrowRight", 0, 0, 2000), 10);
  assert.equal(keyStep("ArrowLeft", 5, 0, 2000), 0);
  assert.equal(keyStep("PageUp", 0, 0, 2000), 100);
  assert.equal(keyStep("PageDown", 2000, 0, 2000), 1900);
  assert.equal(keyStep("Home", 500, 0, 2000), 0);
  assert.equal(keyStep("End", 500, 0, 2000), 2000);
  assert.equal(keyStep("a", 500, 0, 2000), null);
  // a tiny range still moves
  assert.equal(keyStep("ArrowRight", 0, 0, 10), 1);
});

test("gaps lay out as percentages, clipped to the track", () => {
  assert.deepEqual(gapLayout([[200, 300]], 0, 1000), [{ left: 20, width: 10 }]);
  assert.deepEqual(gapLayout([[900, 1200]], 0, 1000), [{ left: 90, width: 10 }]);
  assert.deepEqual(gapLayout([[1200, 1300]], 0, 1000), []);
  assert.deepEqual(gapLayout(null, 0, 1000), []);
});

test("gaps are half-open", () => {
  assert.equal(inGap([[10, 20]], 10), true);
  assert.equal(inGap([[10, 20]], 20), false);
  assert.equal(inGap([[10, 20]], 15), true);
});
