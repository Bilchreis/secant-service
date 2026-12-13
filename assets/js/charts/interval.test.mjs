// node --test assets/js/charts/interval.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { SessionIntervalPlot, parseHost, reportedWindow, sameInterval, zoomAction } from "./interval.mjs";

test("the host's interval: a window, the whole session, or no host", () => {
  assert.deepEqual(parseHost("100,200"), { from: 100, to: 200 });
  assert.equal(parseHost(""), null);
  assert.equal(parseHost("200,100"), null);
  assert.equal(parseHost("soon"), null);
  assert.equal(parseHost(undefined), undefined);
  assert.equal(parseHost(null), undefined);
});

test("a window zooms to its values, the whole session all the way out", () => {
  assert.deepEqual(zoomAction({ from: 1, to: 2 }), { type: "dataZoom", startValue: 1, endValue: 2 });
  assert.deepEqual(zoomAction(null), { type: "dataZoom", start: 0, end: 100 });
});

test("a plot showing all its readings stands for the whole session", () => {
  assert.equal(reportedWindow([0, 1000], [0, 1000]), null);
  assert.equal(reportedWindow([-5, 1005], [0, 1000]), null);
  assert.deepEqual(reportedWindow([100.4, 199.6], [0, 1000]), { from: 100, to: 200 });
  assert.equal(reportedWindow(null, [0, 1000]), null);
});

test("intervals compare to the millisecond", () => {
  assert.ok(sameInterval(null, null));
  assert.ok(!sameInterval(null, { from: 1, to: 2 }));
  assert.ok(sameInterval({ from: 1, to: 2 }, { from: 1.4, to: 2 }));
  assert.ok(!sameInterval({ from: 1, to: 2 }, { from: 3, to: 4 }));
});

// A hook with a fake chart, in a fake page: the plot's host and the window.
function plot({ host = "", windowFetch = true } = {}) {
  globalThis.window = new EventTarget();
  const actions = [];
  const hook = {
    ...SessionIntervalPlot,
    _windowFetch: windowFetch,
    el: { closest: () => (host === null ? null : { dataset: { sessionInterval: host } }) },
    _visible: null,
    _chart: {
      dispatchAction(a) {
        actions.push(a);
        // ECharts tells of a zoom while it dispatches
        hook._noteInterval();
      },
    },
    _visibleWindow() {
      return this._visible;
    },
    _overviewExtent() {
      return [0, 1000];
    },
  };
  hook._listenInterval();
  const told = [];
  window.addEventListener("session-interval:plot", (e) => told.push(e.detail));
  return { hook, actions, told };
}

const settle = () => new Promise((r) => setTimeout(r, 0));

test("a plot opens at its host's interval, and doesn't report its own zoom", async () => {
  const { hook, actions, told } = plot({ host: "100,200" });
  hook._initInterval();
  assert.deepEqual(actions, [{ type: "dataZoom", startValue: 100, endValue: 200 }]);
  await settle();
  assert.deepEqual(told, []);
});

test("the bar's interval moves the plot", () => {
  const { hook, actions } = plot();
  hook._initInterval();
  assert.deepEqual(actions, []);
  window.dispatchEvent(new CustomEvent("session-interval", { detail: { from: 300, to: 400 } }));
  window.dispatchEvent(new CustomEvent("session-interval", { detail: null }));
  assert.deepEqual(actions, [
    { type: "dataZoom", startValue: 300, endValue: 400 },
    { type: "dataZoom", start: 0, end: 100 },
  ]);
});

test("a user's zoom is reported, and a reset as the whole session", async () => {
  const { hook, told } = plot({ host: "100,200" });
  hook._initInterval();
  hook._visible = [150, 180];
  hook._noteInterval();
  await settle();
  hook._visible = [0, 1000];
  hook._noteInterval();
  await settle();
  assert.deepEqual(told, [{ from: 150, to: 180 }, null]);
});

test("a redraw keeping the window reports nothing", async () => {
  const { hook, told } = plot({ host: "100,200" });
  hook._initInterval();
  hook._visible = [100, 200];
  hook._noteInterval();
  await settle();
  assert.deepEqual(told, []);
});

test("a plot outside the history view's host, or without window fetches, takes no part", async () => {
  for (const opts of [{ host: null }, { windowFetch: false }]) {
    const { hook, actions, told } = plot(opts);
    hook._initInterval();
    window.dispatchEvent(new CustomEvent("session-interval", { detail: { from: 1, to: 2 } }));
    hook._visible = [1, 2];
    hook._noteInterval();
    await settle();
    assert.deepEqual(actions, []);
    assert.deepEqual(told, []);
  }
});
