// Every format a time is shown in, in the browser's time zone. A time is Unix
// ms; `dateTime` also takes ISO 8601, which alone carries microseconds.

export const pad = (n, width = 2) => String(n).padStart(width, "0");

const zoneFormat = new Intl.DateTimeFormat(undefined, { timeZoneName: "short" });
// by offset: to name the zone is slow, and it changes only with summer time
const zoneNames = new Map();

function zoneOf(d) {
  const offset = d.getTimezoneOffset();
  if (!zoneNames.has(offset)) {
    const name = zoneFormat.formatToParts(d).find((p) => p.type === "timeZoneName")?.value;
    zoneNames.set(offset, name ?? "");
  }
  return zoneNames.get(offset);
}

function fraction(at, d, precision) {
  if (precision === "millisecond") return `.${pad(d.getMilliseconds(), 3)}`;
  if (precision !== "microsecond") return "";
  const digits = /\.(\d+)/.exec(at)?.[1] ?? pad(d.getMilliseconds(), 3);
  return `.${digits.padEnd(6, "0").slice(0, 6)}`;
}

/**
 * `dd.mm.yyyy hh:mm` with the zone; `precision` ("second", "millisecond",
 * "microsecond") adds to it. null for what is no time.
 */
export function dateTime(at, precision = "minute") {
  const d = new Date(at);
  if (isNaN(d)) return null;
  const date = `${pad(d.getDate())}.${pad(d.getMonth() + 1)}.${d.getFullYear()}`;
  const seconds = precision === "minute" ? "" : `:${pad(d.getSeconds())}`;
  const time = `${pad(d.getHours())}:${pad(d.getMinutes())}${seconds}${fraction(at, d, precision)}`;
  return `${date} ${time} ${zoneOf(d)}`.trimEnd();
}

/** Date and time to the second in the browser's locale, with the month's name. */
export const localeDateTime = (ms) =>
  new Date(ms).toLocaleString(undefined, {
    year: "numeric",
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  });

/** The time of day in the browser's locale. */
export const localeTime = (ms) =>
  new Date(ms).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit" });

/**
 * The time of a reading in a plot: the time of day for today, with the date
 * for other days (long recordings span several).
 */
export function formatTime(ms, now = Date.now()) {
  const d = new Date(ms);
  return d.toDateString() === new Date(now).toDateString()
    ? d.toLocaleTimeString(undefined, { hour12: false })
    : d.toLocaleString(undefined, { hour12: false });
}

/** How long ago something `elapsed` ms old was; 0 s for a time ahead of the clock. */
export function ago(elapsed) {
  const s = Math.max(0, Math.floor(elapsed / 1000));
  if (s < 60) return `${s} s ago`;
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  return `${Math.floor(s / 86400)} d ago`;
}
