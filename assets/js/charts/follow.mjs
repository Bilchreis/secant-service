// The chosen time of a historical system view, for the charts that hold more
// than they show and move along it by themselves.
//
// The server names the time of each state it shows (`sv-cursor`). While the
// timeline is dragged, the pointer is ahead of that: the timeline says where
// it is (`moveCursor`), and the server's times are left out until it is let
// go, or the charts would jump back and forth between the two.

const EVENT = "sv:scrub";

// `at`: where the pointer is; `done`: it was let go there
export function moveCursor(at, done = false) {
  window.dispatchEvent(new CustomEvent(EVENT, { detail: { at, done } }));
}

// Calls `move(at)` with each new time, at most once per frame. Returns the
// function that ends it.
export function followCursor(hook, move) {
  let scrubbing = false;
  let next = null;
  let frame = null;
  const to = (at) => {
    if (!Number.isFinite(at)) return;
    next = at;
    if (frame) return;
    frame = requestAnimationFrame(() => {
      frame = null;
      move(next);
    });
  };
  const scrub = ({ detail: { at, done } }) => {
    scrubbing = !done;
    to(at);
  };
  window.addEventListener(EVENT, scrub);
  hook.handleEvent("sv-cursor", ({ at }) => {
    if (!scrubbing) to(at);
  });
  return () => {
    window.removeEventListener(EVENT, scrub);
    if (frame) cancelAnimationFrame(frame);
  };
}

// The number of leading entries of `items` (in time order) that are not later
// than `t`; `timeOf` gives the time of one.
export function countUntil(items, t, timeOf) {
  let lo = 0;
  let hi = items.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (timeOf(items[mid]) <= t) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

// The points of a recorded x–y plot at the time `at`: `[key, series, first,
// end]` of each series that has any, its points being `[x, y, ms since the
// origin]`. The run may be thinned, and `exact` holds the points loaded for one
// time in it.
export function cutAt({ all, exact, origin, window }, at) {
  const time = (p) => p[2];
  const shown = [];
  for (const [k, s] of exact?.at === at ? exact.series : all) {
    const first = window ? countUntil(s.data, at - window - origin, time) : 0;
    const end = countUntil(s.data, at - origin, time);
    if (end > first) shown.push([k, s, first, end]);
  }
  return shown;
}

const pointTime = (p) => p[0];

// The part of `points` ([[t, value]]) in from..to. With `held`, it starts with
// the value in force at `from`.
export function windowOf(points, from, to, held) {
  const first = countUntil(points, from - 1, pointTime);
  const part = points.slice(first, countUntil(points, to, pointTime));
  if (held && first > 0 && (part.length === 0 || part[0][0] > from)) part.unshift([from, points[first - 1][1]]);
  return part;
}
