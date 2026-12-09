// Display labels for custom system plots. Untrusted node strings: HTML
// tooltips must escape via escHtml; canvas text takes strings directly.

export function escHtml(v) {
  return String(v).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

export function labelMap(series) {
  const map = new Map();
  for (const s of series || []) {
    if (s && typeof s._label === "string" && s._label !== "" && s.name != null) map.set(String(s.name), s._label);
  }
  return map.size > 0 ? map : null;
}

export function labelOf(map, name) {
  return (map && map.get(String(name))) || String(name);
}

export function indexLabel(labels, i) {
  if (!Array.isArray(labels) || !Number.isInteger(i)) return null;
  const l = labels[i];
  return typeof l === "string" && l !== "" ? l : null;
}

export function indexText(labels, i) {
  return indexLabel(labels, i) ?? `[${i}]`;
}

export function indexTick(labels, v) {
  if (!Number.isInteger(v)) return "";
  return indexLabel(labels, v) ?? String(v);
}
