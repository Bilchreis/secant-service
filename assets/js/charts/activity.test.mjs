import { test } from "node:test";
import assert from "node:assert/strict";
import {
  activityAt,
  activityText,
  applyActivityEvents,
  asMarks,
  mergeActivity,
  spliceActivity,
  stripMarks,
} from "./activity.mjs";

const S = 1000;
const MIN = 60 * S;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
const T = Date.UTC(2026, 11, 8, 10, 0, 0);

const scale = (span) => 800 / span;

// single shots of 4 s every 10 minutes, with idle between
function singleShots(days) {
  const out = [];
  for (let t = T; t < T + days * DAY; t += 10 * MIN) {
    out.push([t, t + 4 * S, "acq", null]);
    out.push([t + 4 * S, t + 10 * MIN, "idle", null]);
  }
  return out;
}

const fmt = {
  time: (ms) => new Date(ms).toISOString().slice(11, 19),
  duration: (ms) => `${ms / 1000} s`,
};

test("a 4 s acquisition at a day's zoom is widened to 3 px", () => {
  const pxPerMs = scale(DAY);
  const [m] = stripMarks([[T, T + 4 * S, "acq", null]], pxPerMs);
  assert.equal(m.s, "acq");
  assert.equal(m.t1, T + 4 * S);
  assert.equal(m.d0, T);
  assert.ok(Math.abs((m.d1 - m.d0) * pxPerMs - 3) < 1e-9);
});

test("a long acquisition keeps its width", () => {
  const [m] = stripMarks([[T, T + HOUR, "acq", null]], scale(DAY));
  assert.equal(m.d1, T + HOUR);
});

test("144 single shots a day stay separate at a day's zoom", () => {
  const marks = stripMarks(singleShots(1), scale(DAY));
  assert.equal(marks.length, 144);
  assert.ok(marks.every((m) => m.s === "acq"));
});

test("at a 30-day zoom single shots are merged, with their counts and totals", () => {
  const entries = singleShots(30);
  const marks = stripMarks(entries, scale(30 * DAY));
  assert.ok(marks.length < 100);
  assert.ok(marks.every((m) => m.s === "merged"));
  // every acquisition is in a merged mark, and its 4 s with it
  assert.equal(marks.reduce((n, m) => n + m.x[0], 0), 144 * 30);
  assert.equal(marks.reduce((n, m) => n + m.x[1], 0), 144 * 30 * 4 * S);
});

test("merged entries from the server are merged with their counts added, nil staying nil", () => {
  const pxPerMs = scale(30 * DAY);
  const known = [
    [T, T + HOUR, "merged", [6, 24 * S]],
    [T + HOUR + MIN, T + 2 * HOUR, "merged", [5, 20 * S]],
    [T + 2 * HOUR + MIN, T + 2 * HOUR + 2 * MIN, "acq", null],
  ];
  const [merged] = stripMarks(known, pxPerMs);
  assert.deepEqual(merged.x, [12, 44 * S + MIN]);
  assert.equal(merged.t0, T);
  assert.equal(merged.t1, T + 2 * HOUR + 2 * MIN);

  const unknown = [
    [T, T + HOUR, "merged", null],
    [T + HOUR + MIN, T + 2 * HOUR, "merged", [5, 20 * S]],
  ];
  assert.equal(stripMarks(unknown, pxPerMs)[0].x, null);
});

test("an acquisition and its holds, back to back, stay apart and count once when merged", () => {
  const hold = [
    [T, T + 5 * MIN, "acq", null],
    [T + 5 * MIN, T + 7 * MIN, "held", null],
    [T + 7 * MIN, T + 10 * MIN, "acq", null],
  ];
  const fine = stripMarks(hold, scale(HOUR));
  assert.deepEqual(fine.map((m) => m.s), ["acq", "held", "acq"]);

  // a coarse zoom, with a second acquisition close by: one merged mark of two
  const coarse = stripMarks([...hold, [T + 11 * MIN, T + 12 * MIN, "acq", null]], scale(30 * DAY));
  assert.equal(coarse.length, 1);
  assert.deepEqual(coarse[0].x, [2, 11 * MIN]);
});

test("an ongoing acquisition reaches the right edge and is never joined", () => {
  const marks = stripMarks(
    [
      [T, T + 4 * S, "acq", null],
      [T + 5 * S, null, "acq", null],
    ],
    scale(30 * DAY),
  );
  assert.equal(marks.length, 2);
  assert.equal(marks[1].d1, Infinity);
  assert.equal(marks[1].t1, null);
});

test("idle entries have no mark", () => {
  assert.deepEqual(stripMarks([[T, T + HOUR, "idle", null]], scale(DAY)), []);
});

test("the detail of a window replaces the overview there", () => {
  const overview = [
    [T, T + 10 * HOUR, "merged", [100, HOUR]],
    [T + 10 * HOUR, T + 20 * HOUR, "idle", null],
  ];
  const detail = {
    from: T + 2 * HOUR,
    to: T + 3 * HOUR,
    entries: [
      [T + 2 * HOUR, T + 2 * HOUR + 4 * S, "acq", null],
      [T + 2 * HOUR + 4 * S, T + 2 * HOUR + 10 * MIN, "idle", null],
    ],
  };
  assert.deepEqual(spliceActivity(overview, detail), [
    [T, T + 2 * HOUR, "merged", [100, HOUR]],
    [T + 2 * HOUR, T + 2 * HOUR + 4 * S, "acq", null],
    [T + 2 * HOUR + 4 * S, T + 2 * HOUR + 10 * MIN, "idle", null],
    [T + 3 * HOUR, T + 10 * HOUR, "merged", [100, HOUR]],
    [T + 10 * HOUR, T + 20 * HOUR, "idle", null],
  ]);
});

test("a detail entry's true times reach past its window and cover the overview there", () => {
  const overview = [[T, T + 3 * HOUR, "acq", null]];
  const detail = { from: T + HOUR, to: T + 2 * HOUR, entries: [[T, T + 3 * HOUR, "acq", null]] };
  assert.deepEqual(spliceActivity(overview, detail), [[T, T + 3 * HOUR, "acq", null]]);
});

test("live events open and close entries, and leave unknown", () => {
  const loaded = [[T, T + MIN, "idle", null], [T + MIN, null, "idle", null]];
  const go = { closed: [T + MIN, T + 2 * MIN, "idle", null], open: [T + 2 * MIN, null, "acq", null] };
  const done = { closed: [T + 2 * MIN, T + 3 * MIN, "acq", null], open: [T + 3 * MIN, null, "idle", null] };
  const disconnect = { closed: [T + 3 * MIN, T + 4 * MIN, "idle", null], open: null };

  assert.deepEqual(applyActivityEvents(loaded, [go]), [
    [T, T + MIN, "idle", null],
    [T + MIN, T + 2 * MIN, "idle", null],
    [T + 2 * MIN, null, "acq", null],
  ]);

  const after = applyActivityEvents(loaded, [go, done, disconnect]);
  assert.deepEqual(after.slice(-2), [
    [T + 2 * MIN, T + 3 * MIN, "acq", null],
    [T + 3 * MIN, T + 4 * MIN, "idle", null],
  ]);
  assert.ok(after.every((e) => e[1] != null));

  // after a reconnect: open again from unknown
  const again = applyActivityEvents(after, [{ closed: null, open: [T + 5 * MIN, null, "acq", null] }]);
  assert.deepEqual(again[again.length - 1], [T + 5 * MIN, null, "acq", null]);
});

test("a reply that already holds a live change does not double it", () => {
  const go = { closed: null, open: [T, null, "acq", null] };
  const done = { closed: [T, T + MIN, "acq", null], open: [T + MIN, null, "idle", null] };
  const detail = { from: T - HOUR, to: T + 2 * MIN, entries: [[T, T + MIN, "acq", null], [T + MIN, null, "idle", null]] };
  assert.deepEqual(mergeActivity([], detail, [go, done]), [
    [T, T + MIN, "acq", null],
    [T + MIN, null, "idle", null],
  ]);
});

test("activityAt finds the mark under the pointer, idle time included", () => {
  const entries = [
    [T, T + MIN, "idle", null],
    [T + MIN, T + 2 * MIN, "acq", null],
    [T + 2 * MIN, null, "idle", null],
  ];
  const marks = stripMarks(entries, scale(HOUR));
  assert.equal(activityAt(T + 90 * S, marks).s, "acq");
  assert.equal(activityAt(T + 30 * S, marks), null);
  const idle = asMarks(entries.filter((e) => e[2] === "idle"));
  assert.equal(activityAt(T + 30 * S, idle).s, "idle");
  assert.equal(activityAt(T + 10 * HOUR, idle).t0, T + 2 * MIN);
});

test("activityAt finds a widened mark over the next one", () => {
  const marks = [
    { t0: T, t1: T + S, s: "acq", x: null, d0: T, d1: T + 10 * S },
    { t0: T + 5 * S, t1: T + 6 * S, s: "acq", x: null, d0: T + 5 * S, d1: T + 6 * S },
  ];
  assert.equal(activityAt(T + 8 * S, marks).t0, T);
});

test("the readout texts", () => {
  const now = T + HOUR;
  const m = (e) => asMarks([e])[0];
  assert.equal(activityText(m([T, T + 4 * S, "acq", null]), now, fmt), "Acquiring\n10:00:00 → 10:00:04 · 4 s");
  assert.equal(activityText(m([T, T + 4 * S, "held", null]), now, fmt), "Held\n10:00:00 → 10:00:04 · 4 s");
  assert.equal(activityText(m([T, T + 60 * S, "idle", null]), now, fmt), "Idle\n10:00:00 → 10:01:00 · 60 s");
  assert.equal(
    activityText(m([T, T + 4 * S, "acq", ["ERROR", "overload"]]), now, fmt),
    "Acquiring\n10:00:00 → 10:00:04 · 4 s\nended in ERROR: overload",
  );
  assert.equal(
    activityText(m([T, T + 4 * S, "held", ["ERROR", "lost"]]), now, fmt),
    "Held\n10:00:00 → 10:00:04 · 4 s\nended in ERROR: lost",
  );
  assert.equal(activityText(m([T, null, "acq", null]), now, fmt), "Acquiring\nsince 10:00:00 · 3600 s, ongoing");
  assert.equal(
    activityText(m([T, T + HOUR, "merged", [12, 48 * S]]), now, fmt),
    "12 acquisitions\n10:00:00 → 11:00:00 · 3600 s\n48 s acquiring",
  );
  assert.equal(activityText(m([T, T + HOUR, "merged", null]), now, fmt), "Acquisitions\n10:00:00 → 11:00:00 · 3600 s");
});
