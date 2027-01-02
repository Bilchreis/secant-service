// How fresh a reading is, from the data attributes that
// SecantServiceWeb.Components.ValueFreshness gives its element.
import { ago, dateTime } from "./time.mjs";

// null for a reading without a time and for a recorded one
const elapsedOf = ({ mode, tsMs }, now) => (tsMs && mode !== "historical" ? now - Number(tsMs) : null);

const ageText = (elapsed) => `updated ${ago(elapsed)}`;

/**
 * `{age, stale}` of a reading at the time `now`. `age`: how old it is once that
 * is past the threshold, else ""; `stale`: a boolean for a live read-only
 * reading, else null.
 */
export function freshness(reading, now) {
  const elapsed = elapsedOf(reading, now);
  const threshold = Number(reading.thresholdMs);
  const past = elapsed !== null && threshold > 0 && elapsed > threshold;
  return {
    age: past ? ageText(elapsed) : "",
    stale: elapsed !== null && reading.readonly === "true" ? past : null,
  };
}

/** The time of a reading, null without one. */
export function timeText({ tsMs, tsSource }) {
  const time = tsMs ? dateTime(Number(tsMs), "second") : null;
  return time && tsSource === "received_at" ? `${time} (received)` : time;
}

/** What is known about a reading at the time `now`, null for nothing. */
export function tooltipText(reading, now) {
  const elapsed = elapsedOf(reading, now);
  const age = elapsed !== null && ageText(elapsed);
  return [reading.baseTitle, age, timeText(reading), reading.e].filter(Boolean).join(" · ") || null;
}
