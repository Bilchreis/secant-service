// node --test assets/js/charts/interval.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { SessionIntervalPlot, covers, parseHost, plotBounds, reportedWindow, sameInterval, zoomAction } from "./interval.mjs";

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

test("the plot's axis spans the session, and readings beyond it", () => {
  assert.deepEqual(plotBounds(0, 1000, [200, 800]), [0, 1000]);
  assert.deepEqual(plotBounds(0, 1000, [-50, 1200]), [-50, 1200]);
  assert.deepEqual(plotBounds(0, 1000, null), [0, 1000]);
  assert.equal(plotBounds(NaN, 1000, [0, 1]), null);
  assert.equal(plotBounds(1000, 1000, [0, 1]), null);
  assert.ok(covers([0, 1000], [0, 1000]));
  assert.ok(!covers([0, 1000], [0, 1200]));
  assert.ok(!covers(null, [0, 1]));
});

// A hook with a fake chart, in a fake page: the plot's host (with the
// session's start and end) and the window.
function plot({ host = "", windowFetch = true, session = [0, 1000] } = {}) {
  globalThis.window = new EventTarget();
  const actions = [];
  const dataset = { sessionInterval: host, sessionStart: String(session[0]), sessionEnd: String(session[1]) };
  const hook = {
    ...SessionIntervalPlot,
    _windowFetch: windowFetch,
    el: { closest: () => (host === null ? null : { dataset }) },
    _visible: null,
    _rebuilds: 0,
    _cursorOn() {
      return false;
    },
    // draws the option again, its axis to the host's session
    _rebuild() {
      this._rebuilds++;
      this._withInterval({ xAxis: { type: "time" } });
    },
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
      return [200, 800];
    },
  };
  hook._listenInterval();
  hook._rebuild();
  hook._rebuilds = 0;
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

test("an interval beyond the plot's readings is shown as asked", async () => {
  const { hook, actions, told } = plot({ host: "900,1000" });
  hook._initInterval();
  assert.deepEqual(actions, [{ type: "dataZoom", startValue: 900, endValue: 1000 }]);
  assert.equal(hook._rebuilds, 0);
  // a pan reports the window shown, exact on a session-wide axis
  hook._visible = [850, 950];
  hook._noteInterval();
  await settle();
  assert.deepEqual(told, [{ from: 850, to: 950 }]);
});

test("the axis spans the session, so a window over all of it is the whole session", async () => {
  const { hook, told } = plot({ host: "100,200" });
  hook._initInterval();
  // all the readings, but not the session
  hook._visible = [200, 800];
  hook._noteInterval();
  await settle();
  hook._visible = [0, 1000];
  hook._noteInterval();
  await settle();
  assert.deepEqual(told, [{ from: 200, to: 800 }, null]);
});

test("a session grown past the plot's axis draws the axis again first", () => {
  const { hook, actions } = plot();
  hook._initInterval();
  hook.el.closest().dataset.sessionEnd = "1500";
  window.dispatchEvent(new CustomEvent("session-interval", { detail: { from: 1200, to: 1500 } }));
  assert.equal(hook._rebuilds, 1);
  assert.deepEqual(hook._axisBounds, [0, 1500]);
  assert.deepEqual(actions, [{ type: "dataZoom", startValue: 1200, endValue: 1500 }]);
});
