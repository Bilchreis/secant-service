// node --test assets/js/value_freshness.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

import { dateTime } from "./time.mjs";
import { freshness, timeText, tooltipText } from "./value_freshness.mjs";

const NOW = 1_700_000_100_000;
const reading = (elapsed, more = {}) => ({
  mode: "live",
  tsMs: String(NOW - elapsed),
  tsSource: "t",
  thresholdMs: "20000",
  readonly: "true",
  ...more,
});

test("a reading is stale, and shows its age, only past the threshold", () => {
  const { stale, age } = freshness(reading(20_000), NOW);
  assert.deepEqual([stale, age], [false, ""]);
  const past = freshness(reading(20_001), NOW);
  assert.deepEqual([past.stale, past.age], [true, "updated 20 s ago"]);
});

test("a writable value shows its age but is never stale", () => {
  const { stale, age } = freshness(reading(7_200_000, { readonly: "false" }), NOW);
  assert.deepEqual([stale, age], [null, "updated 2 h ago"]);
});

test("without a threshold there is neither", () => {
  const { stale, age } = freshness(reading(7_200_000, { thresholdMs: undefined, readonly: "false" }), NOW);
  assert.deepEqual([stale, age], [null, ""]);
});

test("a recorded reading has no age", () => {
  const old = reading(7_200_000, { mode: "historical" });
  const time = dateTime(NOW - 7_200_000, "second");
  assert.deepEqual(freshness(old, NOW), { age: "", stale: null });
  assert.equal(tooltipText(old, NOW), time);
});

test("the tooltip says what, how old, when and how exact", () => {
  const all = reading(3_400, { baseTitle: "ramping", e: "± 0.02 K", tsSource: "received_at" });
  const time = `${dateTime(NOW - 3_400, "second")} (received)`;
  assert.equal(timeText(all), time);
  assert.equal(tooltipText(all, NOW), `ramping · updated 3 s ago · ${time} · ± 0.02 K`);
  // a node's clock ahead of the browser's
  assert.match(tooltipText(reading(-5_000), NOW), /^updated 0 s ago · /);
});

test("without a time only the text and the error are left", () => {
  const none = { mode: "live", readonly: "true", thresholdMs: "20000" };
  assert.deepEqual(freshness(none, NOW), { age: "", stale: null });
  assert.deepEqual([timeText(none), tooltipText(none, NOW)], [null, null]);
  assert.equal(tooltipText({ ...none, baseTitle: "Node disconnected" }, NOW), "Node disconnected");
});
