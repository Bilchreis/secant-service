// Shared by the chart hooks: theme, palette, number formatting and the
// timers and observers that keep many charts on a page cheap.

export const maxPoints = 20000;
// array plots buffer one point per element per reading
export const maxArrayPoints = 400000;

// Heatmap / Lines for 1-D array plots, remembered per browser.
export const ARRAY_MODE_KEY = "secant:array-mode";
export const readArrayMode = () => {
  try {
    return localStorage.getItem(ARRAY_MODE_KEY) === "lines" ? "lines" : "heatmap";
  } catch (_e) {
    return "heatmap";
  }
};

// min/mean/max band on historical number lines, on by default and
// remembered per browser.
const BAND_KEY = "secant:envelope";
export const readBandPref = () => {
  try {
    return localStorage.getItem(BAND_KEY) !== "off";
  } catch (_e) {
    return true;
  }
};
export const writeBandPref = (on) => {
  try {
    localStorage.setItem(BAND_KEY, on ? "on" : "off");
  } catch (_e) {}
};

// Line colours for array elements: index 0 → violet … last → rose, so the
// order reads at a glance; all stops stay visible on light and dark.
export const ARRAY_LINE_STOPS = [
  [139, 92, 246],
  [56, 189, 248],
  [16, 185, 129],
  [245, 158, 11],
  [244, 63, 94],
];
// Text from the node's description (units, names) going into tooltip HTML.
export { escHtml } from "./labels.mjs";

// Axis and scale labels that stay readable for tiny or huge values
// (e.g. partial pressures of 1e-13 mbar): exponent form outside 1e-3 … 1e6.
export function formatAxisNumber(v) {
  if (typeof v !== "number" || !isFinite(v)) return String(v);
  if (v === 0) return "0";
  const a = Math.abs(v);
  if (a < 1e-3 || a >= 1e6) {
    const [m, e] = v.toExponential(2).split("e");
    return `${Number(m)}e${Number(e)}`;
  }
  return String(Number(v.toPrecision(4)));
}

export function arrayLineColor(i, n) {
  if (n <= 1) return "rgb(139, 92, 246)";
  const x = (i / (n - 1)) * (ARRAY_LINE_STOPS.length - 1);
  const k = Math.min(Math.floor(x), ARRAY_LINE_STOPS.length - 2);
  const f = x - k;
  const a = ARRAY_LINE_STOPS[k];
  const b = ARRAY_LINE_STOPS[k + 1];
  return `rgb(${a.map((v, j) => Math.round(v + (b[j] - v) * f)).join(", ")})`;
}

// Shared interval driver: runs `onTick(hook)` for all registered hooks using
// a single timer, stopping it automatically when the last hook unregisters.
export function createTickDriver(intervalMs, onTick) {
  return {
    _instances: new Set(),
    _timer: null,
    register(hook) {
      this._instances.add(hook);
      if (!this._timer) this._timer = setInterval(() => this._tick(), intervalMs);
    },
    unregister(hook) {
      this._instances.delete(hook);
      if (this._instances.size === 0 && this._timer) {
        clearInterval(this._timer);
        this._timer = null;
      }
    },
    _tick() {
      for (const hook of this._instances) {
        try {
          onTick(hook);
        } catch (error) {
          console.error("Chart tick error:", error);
        }
      }
    },
  };
}

// Shared IntersectionObserver wrapper keyed by DOM element.
export function createVisibilityObserver(onChange) {
  const callbacks = new WeakMap();
  const observer =
    typeof IntersectionObserver !== "undefined"
      ? new IntersectionObserver((entries) => {
          entries.forEach((entry) => {
            const hook = callbacks.get(entry.target);
            if (hook) onChange(hook, entry.isIntersecting);
          });
        })
      : null;

  return {
    observe(el, hook) {
      callbacks.set(el, hook);
      observer && observer.observe(el);
    },
    unobserve(el) {
      callbacks.delete(el);
      observer && observer.unobserve(el);
    },
  };
}

export const ChartFlushDriver = createTickDriver(1000, (hook) => hook._flushBuffer());

export const ChartVisibilityObserver = createVisibilityObserver((hook, visible) => {
  hook._isVisible = visible;
  if (visible && hook._catchUpCursor) hook._catchUpCursor();
});

// ---------------------------------------------------------------------------
// Theme helpers: charts follow the light/dark theme of the page
// ---------------------------------------------------------------------------

export const prefersDark =
  typeof window !== "undefined" && window.matchMedia
    ? window.matchMedia("(prefers-color-scheme: dark)")
    : { matches: false, addEventListener() {} };

export function isDarkTheme() {
  if (typeof document === "undefined") return false;
  const theme = document.documentElement.getAttribute("data-theme");
  if (theme === "dark") return true;
  if (theme === "light") return false;
  return prefersDark.matches;
}

// Series palette: instrument cobalt-cyan first, then colours that stay clearly
// separated in both light and dark themes (distinct lightness and hue).
export const CHART_PALETTE = ["#0b86d1", "#7c5ce6", "#d98f00", "#129e68", "#e04a62", "#6b778a", "#c94695", "#6aa829"];

// Notify mounted charts when the theme changes (theme toggle or OS setting).
export const ThemeWatch = {
  _listeners: new Set(),
  add(fn) { this._listeners.add(fn); },
  remove(fn) { this._listeners.delete(fn); },
  _fire() { this._listeners.forEach((fn) => fn()); },
};

if (typeof MutationObserver !== "undefined" && typeof document !== "undefined") {
  new MutationObserver(() => ThemeWatch._fire()).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ["data-theme"],
  });
}
prefersDark.addEventListener("change", () => ThemeWatch._fire());

// Width of a time bucket for the resolution label: 900000 → "15 min"
export const formatBucket = (ms) => {
  const units = [[86_400_000, "d"], [3_600_000, "h"], [60_000, "min"], [1_000, "s"]];
  for (const [size, unit] of units) {
    if (ms >= size) return `${+(ms / size).toFixed(1)} ${unit}`;
  }
  return `${ms} ms`;
};

// Time of a reading for tooltips and labels: the time of day for today,
// with the date for other days (long recordings span several).
export function formatTime(ms) {
  const d = new Date(ms);
  return d.toDateString() === new Date().toDateString()
    ? d.toLocaleTimeString([], { hour12: false })
    : d.toLocaleString([], { hour12: false });
}
