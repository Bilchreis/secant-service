import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createPrefs, effective, other } from "./view_prefs.mjs";

// The definitions in the inline script that applies them before the first paint:
// it must agree with view_prefs.mjs in every window.
const layout = readFileSync(
  new URL("../../lib/secant_service_web/components/layouts/root.html.heex", import.meta.url),
  "utf8",
);
const inline = [...layout.matchAll(/<script>([^]*?)<\/script>/g)]
  .map((m) => m[1])
  .find((code) => code.includes("secantViewChoices"));

function runInline({ width = 2560, stored = {}, storage } = {}) {
  const attrs = {};
  const context = {
    window: {},
    localStorage: storage?.() ?? { getItem: (k) => stored[k] ?? null },
    matchMedia: (q) => ({ matches: width >= Number(q.match(/\d+/)[0]) }),
    document: {
      fullscreenEnabled: true,
      documentElement: { setAttribute: (a, v) => (attrs[a] = v), toggleAttribute() {} },
    },
  };
  new Function(...Object.keys(context), inline)(...Object.values(context));
  return { attrs, choices: context.window.secantViewChoices };
}

const { choices } = runInline();

function page({ width = 2560, stored = {}, storage } = {}) {
  const attrs = {};
  const changes = [];
  const env = {
    root: { getAttribute: (a) => attrs[a] ?? null, setAttribute: (a, v) => (attrs[a] = v) },
    atLeast: (px) => width >= px,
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
  const window = (width) => (px) => width >= px;
  assert.equal(effective(choices.rail, null, window(1800)), "open");
  assert.equal(effective(choices.rail, null, window(1799)), "collapsed");
  assert.equal(effective(choices.scale, undefined, window(768)), "fit");
  assert.equal(effective(choices.scale, undefined, window(767)), "full");
});

test("a stored choice wins, an unknown one does not", () => {
  assert.equal(effective(choices.rail, "open", () => false), "open");
  assert.equal(effective(choices.rail, "sideways", () => false), "collapsed");
});

test("the other of two values", () => {
  assert.equal(other(choices.scale, "fit"), "full");
  assert.equal(other(choices.scale, "full"), "fit");
});

test("the advanced details are off until switched on, in every window", () => {
  for (const width of [375, 2560]) {
    const { prefs, attrs, stored } = page({ width });
    assert.equal(attrs["data-advanced"], "off");
    prefs.toggle("advanced");
    assert.equal(attrs["data-advanced"], "on");
    assert.equal(stored["secant:advanced"], "on");
  }
});

test("the module cards are grouped until compact is chosen, in every window", () => {
  for (const width of [375, 2560]) {
    const { prefs, attrs, stored } = page({ width });
    assert.equal(attrs["data-module-groups"], "on");
    prefs.toggle("groups");
    assert.equal(attrs["data-module-groups"], "off");
    assert.equal(stored["secant:module-groups"], "off");
    // before the first paint of the next page
    assert.equal(runInline({ width, stored }).attrs["data-module-groups"], "off");
  }
});

test("the first toggle acts, with either default", () => {
  for (const [width, after] of [[2560, "collapsed"], [1536, "open"]]) {
    const { prefs, attrs, stored } = page({ width });
    prefs.toggle("rail");
    assert.equal(attrs["data-sv-rail"], after);
    assert.equal(stored["secant:system-rail"], after);
  }
});

test("without a choice the default follows the window, with one it stays", () => {
  const { prefs, attrs, resize } = page();
  resize(1000);
  assert.equal(attrs["data-sv-rail"], "collapsed");
  prefs.set("rail", "open");
  resize(400);
  assert.equal(attrs["data-sv-rail"], "open");
  assert.equal(attrs["data-sv-scale"], "full");
});

test("a browser that does not store keeps the choice while the page is open", () => {
  const { prefs, attrs, resize } = page({
    storage: () => {
      throw new Error("blocked");
    },
  });
  prefs.set("scale", "full");
  resize(2000);
  assert.equal(attrs["data-sv-scale"], "full");
});

test("only real changes are told, and only known values taken", () => {
  const { prefs, attrs, changes } = page();
  changes.length = 0;
  prefs.set("scale", "fit");
  prefs.set("scale", "huge");
  assert.deepEqual(changes, []);
  assert.equal(attrs["data-sv-scale"], "fit");
  prefs.set("scale", "full");
  assert.deepEqual(changes, ["scale"]);
});

test("the script before the first paint has the same values", () => {
  const key = choices.rail.key;
  const blocked = () => ({
    getItem: () => {
      throw new Error("blocked");
    },
  });
  for (const width of [375, 767, 768, 1799, 1800, 2560])
    for (const env of [{}, { stored: { [key]: "open" } }, { stored: { [key]: "x" } }, { storage: blocked }])
      assert.deepEqual(runInline({ width, ...env }).attrs, page({ width, ...env }).attrs);
});

test("a choice that cannot be stored wins over the stored one", () => {
  const storage = () => ({
    getItem: () => "fit",
    setItem: () => {
      throw new Error("full");
    },
  });
  const { prefs, attrs } = page({ storage });
  assert.equal(attrs["data-sv-scale"], "fit");
  prefs.set("scale", "full");
  prefs.refresh();
  assert.equal(attrs["data-sv-scale"], "full");
});
