import assert from "node:assert/strict";
import { test } from "node:test";
import { CopyToClipboard } from "./copy_button.mjs";

// A mounted button on a page whose clipboard is `clipboard`. Its element can
// only be changed through `this.js()`, as LiveView undoes anything else.
function mount(t, clipboard) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  t.mock.method(console, "error", () => {});
  const before = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard } });
  t.after(() => Object.defineProperty(globalThis, "navigator", before));

  const attrs = { "data-tip": "the uuid" };
  const classes = new Set();
  let click;
  const hook = Object.assign(Object.create(CopyToClipboard), {
    el: {
      dataset: Object.freeze({ tip: "the uuid", copy: "the uuid" }),
      addEventListener: (_type, listener) => (click = listener),
    },
    js: () => ({
      setAttribute: (_el, name, value) => (attrs[name] = value),
      addClass: (_el, name) => classes.add(name),
      removeClass: (_el, name) => classes.delete(name),
    }),
  });
  hook.mounted();

  return {
    hook,
    click: async () => {
      click();
      await new Promise(setImmediate);
    },
    tick: (ms) => t.mock.timers.tick(ms),
    shown: () => [attrs["data-tip"], ...classes],
  };
}

const HINT = ["the uuid"];
const COPIED = ["✓ Copied!", "tooltip-success"];
const FAILED = ["✗ Failed to copy", "tooltip-error"];

test("says for two seconds that it copied", async (t) => {
  const written = [];
  const button = mount(t, { writeText: async (text) => written.push(text) });
  await button.click();
  assert.deepEqual(written, ["the uuid"]);
  assert.deepEqual(button.shown(), COPIED);
  button.tick(1999);
  assert.deepEqual(button.shown(), COPIED);
  button.tick(1);
  assert.deepEqual(button.shown(), HINT);
});

test("says that it failed when the browser refuses, or has no clipboard", async (t) => {
  for (const clipboard of [{ writeText: () => Promise.reject(new Error("denied")) }, undefined]) {
    await t.test(clipboard ? "refused" : "none", async (t) => {
      const button = mount(t, clipboard);
      await button.click();
      assert.deepEqual(button.shown(), FAILED);
      button.tick(2000);
      assert.deepEqual(button.shown(), HINT);
    });
  }
});

test("pressed again, the two seconds start anew", async (t) => {
  let allowed = true;
  const button = mount(t, {
    writeText: async () => {
      if (!allowed) throw new Error("denied");
    },
  });
  await button.click();
  button.tick(1000);
  allowed = false;
  await button.click();
  assert.deepEqual(button.shown(), FAILED);
  button.tick(1999);
  assert.deepEqual(button.shown(), FAILED);
  button.tick(1);
  assert.deepEqual(button.shown(), HINT);
});

test("a button that is gone is left alone", async (t) => {
  const button = mount(t, { writeText: async () => {} });
  await button.click();
  button.hook.destroyed();
  button.tick(2000);
  assert.deepEqual(button.shown(), COPIED);
});

test("also when it goes before the browser has answered", async (t) => {
  let answer;
  const button = mount(t, { writeText: () => new Promise((resolve) => (answer = resolve)) });
  await button.click();
  button.hook.destroyed();
  answer();
  await new Promise(setImmediate);
  assert.deepEqual(button.shown(), HINT);
});

test("a late answer to an earlier press does not replace that of the last one", async (t) => {
  const answers = [];
  const button = mount(t, {
    writeText: () => new Promise((resolve, reject) => answers.push({ resolve, reject })),
  });
  await button.click();
  await button.click();
  answers[1].resolve();
  await new Promise(setImmediate);
  button.tick(1000);
  answers[0].reject(new Error("denied"));
  await new Promise(setImmediate);
  assert.deepEqual(button.shown(), COPIED);
  button.tick(1000);
  assert.deepEqual(button.shown(), HINT);
});
