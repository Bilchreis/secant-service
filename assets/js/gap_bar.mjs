// The recording gaps hatched on a track of time: the timeline of a historical
// system view and the session bar.

/** The gaps as `{left, width}` percentages of the track, clipped to it. */
export function gapLayout(gaps, start, end) {
  if (!(end > start)) return [];
  return (gaps || [])
    .map(([g0, g1]) => [Math.max(g0, start), Math.min(g1, end)])
    .filter(([g0, g1]) => g1 > g0)
    .map(([g0, g1]) => ({
      left: ((g0 - start) / (end - start)) * 100,
      width: ((g1 - g0) / (end - start)) * 100,
    }));
}

/** Fills `layer` with the gaps, in stripes `stripe` px wide. */
export function drawGaps(layer, gaps, start, end, stripe) {
  layer.replaceChildren(
    ...gapLayout(gaps, start, end).map(({ left, width }) => {
      const gap = document.createElement("div");
      gap.className = "absolute inset-y-0";
      gap.style.background =
        `repeating-linear-gradient(135deg, transparent 0 ${stripe}px, ` +
        `var(--color-line) ${stripe}px ${2 * stripe}px)`;
      gap.style.left = `${left}%`;
      gap.style.width = `${Math.max(width, 0.3)}%`;
      gap.title = "not recorded";
      return gap;
    }),
  );
}
