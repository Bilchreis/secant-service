// node --test assets/js/time.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

// before the module takes the zone
process.env.TZ = "Asia/Kolkata";
const { ago, dateTime, formatTime, localeDateTime, localeTime } = await import("./time.mjs");

const AT = Date.UTC(2023, 10, 14, 22, 5, 3, 42);

test("a time in the browser's zone, as precise as asked", () => {
  assert.match(dateTime(AT), /^15\.11\.2023 03:35 \S+$/);
  assert.match(dateTime(AT, "second"), /^15\.11\.2023 03:35:03 \S+$/);
  assert.match(dateTime(AT, "millisecond"), /^15\.11\.2023 03:35:03\.042 \S+$/);
  assert.match(dateTime("2023-11-14T22:05:03Z"), /^15\.11\.2023 03:35 \S+$/);
  assert.equal(dateTime("none"), null);
});

test("microseconds are those of the text, which a Date does not hold", () => {
  const micros = (at) => /03:35:03\.(\d+) /.exec(dateTime(at, "microsecond"))[1];
  assert.equal(micros("2023-11-14T22:05:03.042017Z"), "042017");
  assert.equal(micros("2023-11-14T22:05:03.5Z"), "500000");
  assert.equal(micros("2023-11-14T22:05:03Z"), "000000");
  assert.equal(micros(AT), "042000");
});

test("the times in the browser's locale", () => {
  assert.match(localeDateTime(AT), /2023.*35.03/);
  assert.match(localeTime(AT), /35.03/);
  assert.doesNotMatch(localeTime(AT), /2023/);
});

test("a reading of today has no date", () => {
  assert.doesNotMatch(formatTime(AT, AT + 1000), /2023/);
  assert.match(formatTime(AT, AT + 86_400_000), /2023/);
});

test("an age in its largest unit, never below zero", () => {
  const S = 1000;
  assert.deepEqual(
    [-5 * S, 3.4 * S, 59.9 * S, 125 * S, 7200 * S, 172_800 * S].map(ago),
    ["0 s ago", "3 s ago", "59 s ago", "2 min ago", "2 h ago", "2 d ago"],
  );
});
