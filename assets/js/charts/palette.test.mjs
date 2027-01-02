import assert from "node:assert/strict";
import { test } from "node:test";

import { CHART_PALETTE, paletteColor, xyColors } from "./palette.mjs";

test("the slots of the palette come round", () => {
  assert.equal(paletteColor(1), CHART_PALETTE[1]);
  assert.equal(paletteColor(CHART_PALETTE.length + 1), CHART_PALETTE[1]);
});

const upTo = (latest) => Array.from({ length: latest + 1 }, (_, k) => k);

test("the latest 12 series of an x-y plot each have their own colour, older ones none", () => {
  const shown = xyColors(upTo(29));
  assert.deepEqual([...shown.keys()].sort((a, b) => a - b), upTo(29).slice(18));
  assert.equal(new Set(shown.values()).size, 12);
  // a series keeps its colour as others come, until it is too old
  assert.equal(xyColors(upTo(30)).get(19), shown.get(19));
  assert.ok(!xyColors(upTo(30)).has(18));
});

test("an early series among few shown has its colour", () => {
  assert.deepEqual([...xyColors([0, 13, 14]).keys()].sort((a, b) => a - b), [0, 13, 14]);
});
