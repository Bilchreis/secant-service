// node --test assets/js/gap_bar.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";

import { gapLayout } from "./gap_bar.mjs";

test("gaps lay out as percentages, clipped to the track", () => {
  assert.deepEqual(gapLayout([[200, 300]], 0, 1000), [{ left: 20, width: 10 }]);
  assert.deepEqual(gapLayout([[900, 1200]], 0, 1000), [{ left: 90, width: 10 }]);
  assert.deepEqual(gapLayout([[1200, 1300]], 0, 1000), []);
  assert.deepEqual(gapLayout(null, 0, 1000), []);
});
