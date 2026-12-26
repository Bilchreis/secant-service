import { test } from "node:test";
import assert from "node:assert/strict";
import { createPrefs, effective, other } from "./view_prefs.mjs";

const choices = {
  scale: { key: "k:scale", attr: "data-scale", values: ["fit", "full"], from: 768 },
  rail: { key: "k:rail", attr: "data-rail", values: ["open", "collapsed"], from: 1800 },
};

function page({ width = 2560, stored = {}, storage } = {}) {
  const attrs = {};
  const changes = [];
  const env = {
    root: { getAttribute: (a) => attrs[a] ?? null, setAttribute: (a, v) => (attrs[a] = v) },
    width: () => width,
    storage:
      storage ||
      (() => ({ getItem: (k) => stored[k] ?? null, setItem: (k, v) => (stored[k] = v) })),
    changed: (name) => changes.push(name),
  };
  const prefs = createPrefs(choices, env);
  prefs.refresh();
  return { prefs, attrs, changes, stored, resize: (w) => ((width = w), prefs.refresh()) };
}

test("the default goes by the window's width", () => {
  assert.equal(effective(choices.rail, null, 1800), "open");
  assert.equal(effective(choices.rail, null, 1799), "collapsed");
  assert.equal(effective(choices.scale, undefined, 375), "full");
});

test("a stored choice wins, an unknown one does not", () => {
  assert.equal(effective(choices.rail, "open", 375), "open");
  assert.equal(effective(choices.rail, "sideways", 375), "collapsed");
});

test("the other of two values", () => {
  assert.equal(other(choices.scale, "fit"), "full");
  assert.equal(other(choices.scale, "full"), "fit");
});

test("the first toggle acts, with either default", () => {
  for (const [width, after] of [[2560, "collapsed"], [1536, "open"]]) {
    const { prefs, attrs, stored } = page({ width });
    prefs.toggle("rail");
    assert.equal(attrs["data-rail"], after);
    assert.equal(stored["k:rail"], after);
  }
});

test("without a choice the default follows the window, with one it stays", () => {
  const { prefs, attrs, resize } = page();
  resize(1000);
  assert.equal(attrs["data-rail"], "collapsed");
  prefs.set("rail", "open");
  resize(400);
  assert.equal(attrs["data-rail"], "open");
  assert.equal(attrs["data-scale"], "full");
});

test("a browser that does not store keeps the choice while the page is open", () => {
  const { prefs, attrs, resize } = page({
    storage: () => {
      throw new Error("blocked");
    },
  });
  prefs.set("scale", "full");
  resize(2000);
  assert.equal(attrs["data-scale"], "full");
});

test("only real changes are told, and only known values taken", () => {
  const { prefs, attrs, changes } = page();
  changes.length = 0;
  prefs.set("scale", "fit");
  prefs.set("scale", "huge");
  assert.deepEqual(changes, []);
  assert.equal(attrs["data-scale"], "fit");
  prefs.set("scale", "full");
  assert.deepEqual(changes, ["scale"]);
});
