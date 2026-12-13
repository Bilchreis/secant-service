// node --test assets/js/session_interval.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

import {
  brushLayout,
  centreAt,
  fromLocalInput,
  isWhole,
  moveBrush,
  pickEnd,
  pickStart,
  place,
  presetInterval,
  presetsFor,
  resizeBrush,
  toLocalInput,
} from "./session_interval.mjs";

const M = 60 * 1000;
const H = 60 * M;
// a session 15:25-16:12, in minutes from midnight
const at = (h, m = 0, s = 0) => h * H + m * M + s * 1000;
const S = at(15, 25);
const E = at(16, 12);

test("moving the brush keeps its width", () => {
  assert.deepEqual(moveBrush(at(15, 40), at(16), 10 * M, S, E), { from: at(15, 50), to: at(16, 10) });
});

test("the brush stops at the session's ends", () => {
  assert.deepEqual(moveBrush(at(15, 40), at(16), 30 * M, S, E), { from: at(15, 52), to: at(16, 12) });
  assert.deepEqual(moveBrush(at(15, 40), at(16), -30 * M, S, E), { from: S, to: at(15, 45) });
});

test("an interval wider than the session is the session", () => {
  assert.deepEqual(place(0, 10 * H, S, E), { from: S, to: E });
});

test("clicking outside the brush centres it there", () => {
  assert.deepEqual(centreAt(at(15, 50), 20 * M, S, E), { from: at(15, 40), to: at(16) });
  // near the start: clamped to it
  assert.deepEqual(centreAt(at(15, 30), 20 * M, S, E), { from: S, to: at(15, 45) });
});

test("resizing moves one edge, keeps a minimum width, and stays inside", () => {
  assert.deepEqual(resizeBrush(at(15, 40), at(16), "from", at(15, 30), S, E), {
    from: at(15, 30),
    to: at(16),
  });
  assert.deepEqual(resizeBrush(at(15, 40), at(16), "to", at(16, 30), S, E), { from: at(15, 40), to: E });
  assert.deepEqual(resizeBrush(at(15, 40), at(16), "from", at(15), S, E), { from: S, to: at(16) });
  // dragged past the other edge: a minimum width is left
  assert.deepEqual(resizeBrush(at(15, 40), at(16), "from", at(16, 5), S, E, 1000), {
    from: at(16) - 1000,
    to: at(16),
  });
  assert.deepEqual(resizeBrush(at(15, 40), at(16), "to", at(15, 30), S, E, 1000), {
    from: at(15, 40),
    to: at(15, 40) + 1000,
  });
  // at the session's end, the minimum width pushes the other edge
  assert.deepEqual(resizeBrush(E - 500, E, "from", E, S, E, 1000), { from: E - 1000, to: E });
});

test("typing a start or an end", () => {
  assert.deepEqual(pickStart(at(15, 45, 30), at(15, 40), at(16), S, E), { from: at(15, 45, 30), to: at(16) });
  assert.deepEqual(pickEnd(at(16, 5), at(15, 40), at(16), S, E), { from: at(15, 40), to: at(16, 5) });
});

test("a start after the end keeps the width, clamped into the session", () => {
  assert.deepEqual(pickStart(at(15, 50), at(15, 30), at(15, 40), S, E), { from: at(15, 50), to: at(16) });
  // 16:05 + 20 min is past the end: the width is kept, from the end back
  assert.deepEqual(pickStart(at(16, 5), at(15, 40), at(16), S, E), { from: at(15, 52), to: E });
  // the start itself is clamped into the session
  assert.deepEqual(pickStart(at(14), at(15, 40), at(16), S, E), { from: S, to: at(16) });
});

test("an end before the start keeps the width", () => {
  assert.deepEqual(pickEnd(at(15, 35), at(15, 40), at(16), S, E), { from: at(15, 25), to: at(15, 45) });
  assert.deepEqual(pickEnd(at(15, 50), at(15, 50), at(16), S, E), { from: at(15, 40), to: at(15, 50) });
});

test("an empty or invalid entry changes nothing", () => {
  assert.deepEqual(pickStart(null, at(15, 40), at(16), S, E), { from: at(15, 40), to: at(16) });
  assert.deepEqual(pickEnd(NaN, at(15, 40), at(16), S, E), { from: at(15, 40), to: at(16) });
});

test("presets shorter than the session only", () => {
  assert.deepEqual(
    presetsFor(47 * M).map((p) => p.label),
    ["10 min"]
  );
  assert.deepEqual(
    presetsFor(3 * 24 * H).map((p) => p.label),
    ["10 min", "1 h", "6 h", "1 d"]
  );
  // exactly as long: "all" covers it
  assert.deepEqual(
    presetsFor(H).map((p) => p.label),
    ["10 min"]
  );
});

test("a system view's preset centres on the chosen time", () => {
  const s = at(8);
  const e = at(17);
  assert.deepEqual(presetInterval(H, { mode: "system", at: at(10), from: s, to: e, start: s, end: e }), {
    from: at(9, 30),
    to: at(10, 30),
  });
  assert.deepEqual(presetInterval(H, { mode: "system", at: at(16, 50), from: s, to: e, start: s, end: e }), {
    from: at(16),
    to: e,
  });
});

test("the history view's first preset takes the end of the session", () => {
  assert.deepEqual(presetInterval(10 * M, { mode: "history", from: S, to: E, start: S, end: E }), {
    from: at(16, 2),
    to: E,
  });
});

test("the history view's later presets keep the interval's centre", () => {
  assert.deepEqual(presetInterval(10 * M, { mode: "history", from: at(15, 40), to: at(16), start: S, end: E }), {
    from: at(15, 45),
    to: at(15, 55),
  });
});

test("'all' is the whole session", () => {
  assert.deepEqual(presetInterval(null, { mode: "history", from: at(15, 40), to: at(16), start: S, end: E }), {
    from: S,
    to: E,
  });
  assert.ok(isWhole(S, E, S, E));
  assert.ok(!isWhole(S + 1, E, S, E));
});

test("the brush as percentages of the track", () => {
  const { left, width } = brushLayout(25, 75, 0, 100);
  assert.equal(left, 25);
  assert.equal(width, 50);
  assert.deepEqual(brushLayout(-10, 200, 0, 100), { left: 0, width: 100 });
});

test("datetime-local values in the browser's time zone, both ways", () => {
  const ms = new Date(2026, 11, 13, 15, 40, 5).getTime();
  assert.equal(toLocalInput(ms), "2026-12-13T15:40:05");
  assert.equal(fromLocalInput("2026-12-13T15:40:05"), ms);
  // without seconds, as some browsers send it
  assert.equal(fromLocalInput("2026-12-13T15:40"), ms - 5000);
  // a fraction of a second is read
  assert.equal(fromLocalInput("2026-12-13T15:40:05.250"), ms + 250);
  // the round trip drops milliseconds
  assert.equal(toLocalInput(ms + 999), "2026-12-13T15:40:05");
});

test("invalid text reads as null", () => {
  assert.equal(fromLocalInput(""), null);
  assert.equal(fromLocalInput(undefined), null);
  assert.equal(fromLocalInput("13.12.2026 15:40"), null);
  assert.equal(fromLocalInput("2026-02-31T10:00:00"), null);
  assert.equal(fromLocalInput("2026-12-13T25:00:00"), null);
});
