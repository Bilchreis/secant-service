import { mock, test } from "node:test";
import assert from "node:assert/strict";
import { CURSOR, Cursor, boundAxes, cursorPatch, cursorSeries, followWindow, readingIndex } from "./cursor.mjs";
import { ArrayLatest } from "./array_latest.js";

test("the window is centred on the cursor", () => {
  assert.deepEqual(followWindow(500, 100, [0, 1000]), [450, 550]);
});

test("near either end the window stays inside the plot, keeping its width", () => {
  assert.deepEqual(followWindow(10, 100, [0, 1000]), [0, 100]);
  assert.deepEqual(followWindow(990, 100, [0, 1000]), [900, 1000]);
  assert.deepEqual(followWindow(5000, 100, [0, 1000]), [900, 1000]);
});

test("a plot no longer than the width is shown whole", () => {
  assert.equal(followWindow(50, 100, [0, 100]), null);
  assert.equal(followWindow(50, 1000, [0, 100]), null);
});

test("no window without a cursor, a plot or a width", () => {
  assert.equal(followWindow(null, 100, [0, 1000]), null);
  assert.equal(followWindow(500, 100, null), null);
  assert.equal(followWindow(500, 0, [0, 1000]), null);
});

test("one cursor line per time axis, on a value axis of its grid", () => {
  const style = { color: "red" };
  const single = cursorSeries({ xAxis: { type: "time" }, yAxis: { type: "value" } }, 7, style);
  assert.equal(single.length, 1);
  assert.equal(single[0].id, `${CURSOR}-0`);
  assert.deepEqual(single[0].markLine.data, [{ xAxis: 7 }]);
  assert.deepEqual(single[0].data, []);

  // a struct plot: one grid per field, each with its own axes
  const struct = cursorSeries(
    {
      xAxis: [{ gridIndex: 0 }, { gridIndex: 1 }],
      yAxis: [{ gridIndex: 0 }, { gridIndex: 0 }, { gridIndex: 1 }],
    },
    7,
    style,
  );
  assert.deepEqual(
    struct.map((s) => [s.xAxisIndex, s.yAxisIndex]),
    [
      [0, 0],
      [1, 2],
    ],
  );
});

test("no line while no time is chosen; a patch moves every line", () => {
  const [s] = cursorSeries({ xAxis: {}, yAxis: {} }, null, {});
  assert.deepEqual(s.markLine.data, []);
  assert.deepEqual(cursorPatch(2, 9), [
    { id: `${CURSOR}-0`, markLine: { data: [{ xAxis: 9 }] } },
    { id: `${CURSOR}-1`, markLine: { data: [{ xAxis: 9 }] } },
  ]);
});

test("time axes are fixed to the session, other axes left alone", () => {
  const single = boundAxes({ xAxis: { type: "time" }, yAxis: { type: "value" } }, [10, 90]);
  assert.deepEqual(single.xAxis, { type: "time", min: 10, max: 90 });

  const grids = boundAxes({ xAxis: [{ type: "time" }, { type: "category" }] }, [10, 90]);
  assert.deepEqual(grids.xAxis, [{ type: "time", min: 10, max: 90 }, { type: "category" }]);

  const option = { xAxis: { type: "time" } };
  assert.equal(boundAxes(option, null), option);
});

test("a long array's reading at a time: the last at or before it", () => {
  const times = [100, 200, 300];
  assert.equal(readingIndex(times, 250), 1);
  assert.equal(readingIndex(times, 200), 1);
  assert.equal(readingIndex(times, 999), 2);
  // before the first reading: none
  assert.equal(readingIndex(times, 50), -1);
  assert.equal(readingIndex([], 50), -1);
});

// A long-array plot's hook, as far as following the cursor goes: readings at
// 100, 200 and 300, the one at `drawn` shown, requests recorded.
function arrayHook(drawn) {
  const sent = [];
  const hook = {
    ...ArrayLatest,
    ...Cursor,
    el: {},
    _arrayTimes: [100, 200, 300],
    _arrayLatest: { t: drawn },
    _renderScrub() {},
    _applySnapshot() {},
    pushEventTo(_el, _event, { t }) {
      sent.push(t);
    },
  };
  return { hook, sent };
}

test("one reading request in flight; the newest wanted goes out with the reply", () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const { hook, sent } = arrayHook(100);
    hook._showReadingAt(250);
    hook._showReadingAt(260);
    hook._showReadingAt(270);
    assert.deepEqual(sent, [250]);

    hook._readingArrived(250);
    assert.deepEqual(sent, [250, 270]);
    assert.equal(hook._wantT, 270);

    hook._readingArrived(270);
    assert.equal(hook._cursorSent, null);
  } finally {
    mock.timers.reset();
  }
});

test("back on the reading shown: a reply still on its way does not replace it", () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const { hook, sent } = arrayHook(100);
    hook._showReadingAt(250);
    // the reading at 150 is the one at 100, already drawn
    hook._showReadingAt(150);
    assert.deepEqual(sent, [250]);
    // the listener applies a reply only when it was asked for last
    assert.equal(hook._wantT, null);

    // the late reply arrives: dropped, and nothing more is asked
    hook._readingArrived(250);
    assert.deepEqual(sent, [250]);
    assert.equal(hook._cursorSent, null);
  } finally {
    mock.timers.reset();
  }
});

test("a request without a reply is given up after 5 s, and the newest wanted goes out", () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const { hook, sent } = arrayHook(100);
    hook._showReadingAt(250);
    hook._showReadingAt(260);
    // the read failed: no reply comes
    mock.timers.tick(5000);
    assert.deepEqual(sent, [250, 260]);
  } finally {
    mock.timers.reset();
  }
});

test("the plot's own slider takes over from the cursor", () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const { hook, sent } = arrayHook(100);
    hook._showReadingAt(250);
    // the slider moves to the reading at 200 (its own request)
    hook._scrubTo(1);
    // the next cursor move is not held back by the request the slider replaced
    hook._showReadingAt(260);
    assert.deepEqual(sent, [250, 200, 260]);
  } finally {
    mock.timers.reset();
  }
});
