// node --test assets/js/charts/layout.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

import { keepRanges, movedAPixel, sharedExtent, sliderGrids, stretchGrids } from "./layout.mjs";

test("sliderGrids: panels in pixels move up together, keeping their shares", () => {
  // two panels of a 340 px chart: 44..142 and 174..272 (bottom margin 68)
  const grids = [
    { top: 44, height: 98, left: 60 },
    { top: 174, height: 98, left: 60 },
  ];
  const out = sliderGrids(grids, 340, 40);
  assert.equal(out[0].top, 44);
  assert.equal(out[0].left, 60);
  const bottom = out[1].top + out[1].height;
  // the lowest time axis is 40 px higher
  assert.ok(Math.abs(bottom - (272 - 40)) <= 1);
  assert.ok(out[1].top > out[0].top + out[0].height);
});

test("sliderGrids: one panel moves its bottom up, its top stays", () => {
  const [g] = sliderGrids([{ top: 44, height: 256 }], 340, 40);
  assert.deepEqual([g.top, g.height], [44, 216]);
});

test("sliderGrids: struct grids in percent of the height", () => {
  const out = sliderGrids([{ top: "10%", height: "30%" }, { top: "50%", height: "30%" }], 400, 40);
  // 40..160 and 200..320 → 40..280 squeezed by 40 px
  assert.equal(out[0].top, 40);
  assert.equal(out[1].top + out[1].height, 280);
});

test("sliderGrids: grids placed otherwise, or too little room, are left alone", () => {
  assert.equal(sliderGrids([{ bottom: 40 }], 300, 40), null);
  assert.equal(sliderGrids([{ top: 10, height: 30 }], 300, 40), null);
  assert.equal(sliderGrids([], 300, 40), null);
});

test("stretchGrids: panels fill a higher chart, down to the time axis", () => {
  // placed for 340 px: 44..156 and 188..300
  const grids = [{ top: 44, height: 112, left: 60 }, { top: 188, height: 112 }];
  const out = stretchGrids(grids, 600);
  assert.deepEqual([out[0].top, out[0].left], [44, 60]);
  assert.ok(Math.abs(out[1].top + out[1].height - 560) <= 1);
  // the names between the panels keep their space
  assert.ok(Math.abs(out[1].top - (out[0].top + out[0].height) - 32) <= 1);
  // in a lower one the time axis stays in sight as well
  const low = stretchGrids(grids, 279);
  assert.ok(Math.abs(low[1].top + low[1].height - 239) <= 1);
  assert.equal(low[0].height, low[1].height);
  assert.equal(stretchGrids(grids, 340), null);
  assert.equal(stretchGrids(grids, 0), null);
  assert.equal(stretchGrids([{ top: "10%", height: "30%" }], 600), null);
  assert.equal(stretchGrids(undefined, 600), null);
});

test("sharedExtent: from the first reading of any buffer to now", () => {
  const ts = (p) => p[0];
  assert.deepEqual(sharedExtent([[[500, 1]], [], [[200, 1], [900, 2]]], ts, 1000), [200, 1000]);
  // a node clock ahead of the browser: to its latest reading
  assert.deepEqual(sharedExtent([[[500, 1], [1500, 2]], [[200, 1]]], ts, 1000), [200, 1500]);
  assert.equal(sharedExtent([[], undefined], ts, 1000), null);
});

test("keepRanges: the part chosen on a colour scale stays, all of it is not a choice", () => {
  const scale = { min: 0, max: 100 };
  assert.deepEqual(keepRanges(scale, [{ min: 0, max: 100, range: [20, 50] }]), { ...scale, range: [20, 50] });
  assert.equal(keepRanges(scale, [{ min: 0, max: 100, range: [0, 100] }]), scale);
  assert.equal(keepRanges(scale, undefined), scale);
  assert.deepEqual(keepRanges([scale, scale], [{ min: 0, max: 9 }, { min: 0, max: 9, range: [1, 9] }]), [
    scale,
    { min: 0, max: 9, range: [1, 9] },
  ]);
  // the scale of the load, once readings have widened it
  assert.deepEqual(keepRanges({ min: 0, max: 10 }, [{ min: 0, max: 100, range: [25, 75] }]), {
    min: 0,
    max: 100,
    range: [25, 75],
  });
  assert.equal(keepRanges(undefined, []), undefined);
});

test("movedAPixel: a long window waits until it has moved by a pixel", () => {
  const hour = 3_600_000;
  const at = (now) => ({ xMin: now - hour, xMax: now });
  // 800 px for an hour: 4.5 s each
  assert.equal(movedAPixel(at(hour), at(hour + 1000), 800), false);
  assert.equal(movedAPixel(at(hour), at(hour + 5000), 800), true);
  // ten minutes: every second
  const short = (now) => ({ xMin: now - hour / 6, xMax: now });
  assert.equal(movedAPixel(short(hour), short(hour + 1000), 800), true);
  // another range, the first time, and all readings
  assert.equal(movedAPixel(short(hour), at(hour), 800), true);
  assert.equal(movedAPixel(undefined, at(hour), 800), true);
  assert.equal(movedAPixel({ xMin: null, xMax: null }, { xMin: null, xMax: null }, 800), true);
});
