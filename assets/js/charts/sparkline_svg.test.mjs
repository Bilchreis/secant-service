import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  linePath,
  nearestPoint,
  parseArrayPoints,
  sparkFloorRange,
  sparkRange,
  stepPath,
  valueAt,
} from "./sparkline_svg.mjs";

describe("sparkline_svg", () => {
  it("pads flat ranges and keeps non-flat ranges tight", () => {
    assert.deepEqual(sparkRange(10, 10), { min: 9, max: 11 });
    assert.deepEqual(sparkRange(0, 0), { min: -1, max: 1 });
    assert.deepEqual(sparkRange(2, 8), { min: 2, max: 8 });
  });

  it("enforces a minimum noise floor inside datainfo limits", () => {
    const r = sparkFloorRange(0.0, 0.001, 0, 100);
    assert.equal(r.min, 0);
    assert.equal(r.max, 2);

    const hi = sparkFloorRange(99.9, 100.0, 0, 100);
    assert.equal(hi.min, 98);
    assert.equal(hi.max, 100);
  });

  it("builds step-end SVG path holding the last value to xMax", () => {
    const d = stepPath(
      [
        [0, 0],
        [50, 10],
      ],
      0,
      100,
      0,
      10,
      1000,
      100,
      10
    );
    assert.equal(d, "M0 90H500V10H1000");
    assert.equal(stepPath([], 0, 100, 0, 10), "");
  });

  it("builds polyline SVG path for array waveforms", () => {
    const d = linePath(
      [
        [0, 0],
        [1, 5],
        [2, 10],
      ],
      0,
      2,
      0,
      10,
      1000,
      100,
      10
    );
    assert.equal(d, "M0 90L500 50L1000 10");
  });

  it("looks up held valueAt and nearestPoint accurately", () => {
    const pts = [
      [100, 1],
      [200, 2],
      [400, 4],
    ];
    assert.equal(valueAt(pts, 99), null);
    assert.equal(valueAt(pts, 100), 1);
    assert.equal(valueAt(pts, 350), 2);
    assert.equal(valueAt(pts, 500), 4);

    assert.deepEqual(nearestPoint(pts, 140), [100, 1]);
    assert.deepEqual(nearestPoint(pts, 160), [200, 2]);
    assert.deepEqual(nearestPoint(pts, 500), [400, 4]);
  });

  it("parses both pair arrays and compact flat arrays", () => {
    assert.deepEqual(parseArrayPoints("[[0,1.5],[2,3]]"), [
      [0, 1.5],
      [2, 3],
    ]);
    assert.deepEqual(parseArrayPoints("[1.5,2.5]"), [
      [0, 1.5],
      [1, 2.5],
    ]);
    assert.deepEqual(parseArrayPoints("invalid"), []);
  });
});
