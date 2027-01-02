// Pure parts of the historical system view's timeline hook
// (SecantServiceWeb.SystemView.Timeline): where a time sits on the track,
// which time a position means and keyboard steps. Times are Unix milliseconds.

/** The fraction (0..1) of the track at time `t`. */
export function fractionAt(t, start, end) {
  if (!(end > start)) return 1;
  return Math.min(1, Math.max(0, (t - start) / (end - start)));
}

/** The time (whole ms) at fraction `f` of the track. */
export function timeAt(f, start, end) {
  const clamped = Math.min(1, Math.max(0, f));
  return Math.round(start + clamped * (end - start));
}

/** The time under a pointer at `clientX` over a track spanning `left`..`left + width`. */
export function timeAtPointer(clientX, left, width, start, end) {
  if (!(width > 0)) return end;
  return timeAt((clientX - left) / width, start, end);
}

/**
 * The time after pressing `key` at time `t`: arrows move 1/200 of the
 * range, Page Up/Down 1/20, Home and End jump to the ends. null for any
 * other key.
 */
export function keyStep(key, t, start, end) {
  const range = end - start;
  const small = Math.max(1, Math.round(range / 200));
  const large = Math.max(1, Math.round(range / 20));
  const clamp = (v) => Math.min(end, Math.max(start, v));

  switch (key) {
    case "ArrowRight":
    case "ArrowUp":
      return clamp(t + small);
    case "ArrowLeft":
    case "ArrowDown":
      return clamp(t - small);
    case "PageUp":
      return clamp(t + large);
    case "PageDown":
      return clamp(t - large);
    case "Home":
      return start;
    case "End":
      return end;
    default:
      return null;
  }
}
