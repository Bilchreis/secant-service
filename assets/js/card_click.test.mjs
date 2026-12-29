import assert from "node:assert/strict";
import { test } from "node:test";

import { cardButton } from "./card_click.mjs";

// an element in `parent`, that matches the selectors in `is`
const element = (parent, ...is) => ({
  closest(selectors) {
    const wanted = selectors.split(", ");
    if (is.some((s) => wanted.includes(s))) return this;
    return parent?.closest(selectors) ?? null;
  },
});
const card = (button, parent) => ({
  ...element(parent, "[data-card]"),
  querySelector: (selector) => (selector === "[data-card-open]" ? button : null),
});

test("a click on a free part of a card presses its button", () => {
  const value = element(card("open"));
  assert.equal(cardButton(value, false), "open");
  assert.equal(cardButton(element(null), false), null);
});

test("a click on something with a use of its own does not", () => {
  for (const own of ["button", "input", "a", "form", "dialog", "[phx-click]"]) {
    const icon = element(element(card("open"), own));
    assert.equal(cardButton(icon, false), null, own);
  }
});

test("a click that ends a selection of text does not", () => {
  assert.equal(cardButton(element(card("open")), true), null);
});

test("a card within a card opens itself", () => {
  const channel = card("channel", card("acquisition"));
  assert.equal(cardButton(element(channel), false), "channel");
});
