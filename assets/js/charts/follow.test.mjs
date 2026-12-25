import assert from "node:assert/strict";
import { test } from "node:test";

import { countUntil, followCursor, moveCursor, windowOf } from "./follow.mjs";

const points = [[10, 1], [20, 2], [30, 3], [40, 4]];

test("the entries up to a time", () => {
  const count = (t) => countUntil(points, t, (p) => p[0]);
  assert.deepEqual([5, 10, 25, 40, 99].map(count), [0, 1, 2, 4, 4]);
  assert.equal(countUntil([], 5, (p) => p[0]), 0);
});

test("a window holds the points in it, both ends included", () => {
  assert.deepEqual(windowOf(points, 20, 30, false), [[20, 2], [30, 3]]);
  assert.deepEqual(windowOf(points, 21, 29, false), []);
});

test("a held line starts with the value in force", () => {
  assert.deepEqual(windowOf(points, 25, 35, true), [[25, 2], [30, 3]]);
  assert.deepEqual(windowOf(points, 32, 35, true), [[32, 3]]);
  // a point at the start, or nothing before it
  assert.deepEqual(windowOf(points, 20, 25, true), [[20, 2]]);
  assert.deepEqual(windowOf(points, 0, 12, true), [[10, 1]]);
});

test("the pointer leads while the timeline is dragged", () => {
  const frames = [];
  globalThis.window = new EventTarget();
  globalThis.requestAnimationFrame = (f) => frames.push(f);
  globalThis.cancelAnimationFrame = () => {};
  const flush = () => frames.splice(0).forEach((f) => f());

  let server;
  const seen = [];
  const stop = followCursor({ handleEvent: (_name, f) => (server = f) }, (at) => seen.push(at));

  server({ at: 1 });
  flush();
  // two moves in one frame count once, and the server's older time not at all
  moveCursor(5);
  moveCursor(6);
  server({ at: 2 });
  flush();
  moveCursor(7, true);
  flush();
  server({ at: 7 });
  server({ at: 8 });
  flush();
  assert.deepEqual(seen, [1, 6, 7, 8]);

  stop();
  moveCursor(9);
  flush();
  assert.deepEqual(seen, [1, 6, 7, 8]);
});
