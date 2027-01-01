// A button that copies its `data-copy` and says in its tooltip (`data-tip`)
// for two seconds whether that worked. It changes itself through `this.js()`,
// so that an update of the page meanwhile leaves the feedback in place.

const SHOWN_MS = 2000;
const OUTCOME = {
  copied: { tip: "✓ Copied!", class: "tooltip-success" },
  failed: { tip: "✗ Failed to copy", class: "tooltip-error" },
};

export const CopyToClipboard = {
  mounted() {
    this.hint = this.el.dataset.tip;
    this.el.addEventListener("click", () => this.copy());
  },

  destroyed() {
    this.press = null;
    clearTimeout(this.timer);
  },

  async copy() {
    const press = (this.press = {});
    let outcome = OUTCOME.copied;
    try {
      // a page opened over plain http has no clipboard at all
      await navigator.clipboard.writeText(this.el.dataset.copy);
    } catch (err) {
      console.error("Failed to copy:", err);
      outcome = OUTCOME.failed;
    }
    // not when the button was pressed again meanwhile, or is gone
    if (press === this.press) this.say(outcome);
  },

  say(outcome) {
    clearTimeout(this.timer);
    this.show(outcome.tip, outcome.class);
    this.timer = setTimeout(() => this.show(this.hint), SHOWN_MS);
  },

  show(tip, shown) {
    const js = this.js();
    js.setAttribute(this.el, "data-tip", tip);
    for (const { class: name } of Object.values(OUTCOME)) {
      if (name === shown) js.addClass(this.el, name);
      else js.removeClass(this.el, name);
    }
  },
};
