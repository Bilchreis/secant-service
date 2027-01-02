// Series palette: HZB light blue first, then colours that stay apart in both
// themes (and differ in lightness, not only hue).
export const CHART_PALETTE = ["#009ee0", "#8b5cf6", "#f59e0b", "#10b981", "#f43f5e", "#a3a3a8", "#ec4899", "#84cc16"];

export const paletteColor = (slot) => CHART_PALETTE[slot % CHART_PALETTE.length];

// Of an x–y plot, without the grey: that is how its older series look.
const XY_PALETTE = [
  ...CHART_PALETTE.filter((c) => c !== "#a3a3a8"),
  "#06b6d4",
  "#f97316",
  "#6366f1",
  "#14b8a6",
  "#b45309",
];

// The colours of the series `keys` that an x–y plot shows, by key: only the
// latest have one, as many as there are colours. A series keeps its colour.
export const xyColors = (keys) =>
  new Map(
    [...keys]
      .sort((a, b) => b - a)
      .slice(0, XY_PALETTE.length)
      .map((k) => [k, XY_PALETTE[k % XY_PALETTE.length]]),
  );
