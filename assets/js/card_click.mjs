// A dashboard card opens its module wherever it is clicked, not only on its
// title. The title stays the one real button, for the keyboard and for screen
// readers; a click elsewhere on the card presses it.

// What has a use of its own on a card. A form as a whole: a click that just
// misses its field or button is not meant for the card.
const OWN_USE =
  "a, button, input, select, textarea, label, summary, form, dialog, [role=button], [phx-click]";

// The button that a click on `target` is meant to press, or null.
// `selecting`: the click ended a selection of text, a value to copy perhaps.
export function cardButton(target, selecting) {
  if (selecting || !target?.closest || target.closest(OWN_USE)) return null;
  // the innermost: an acquisition's channels are cards within its card
  return target.closest("[data-card]")?.querySelector("[data-card-open]") ?? null;
}
