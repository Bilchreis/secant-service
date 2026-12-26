// The page of a system view: how its drawings fit the screen, its rail of
// systems, and fullscreen (see "Drawings" in guides/system-views.md).
import { createPrefs, VIEW_CHOICE_EVENT } from "./view_prefs.mjs";

const root = document.documentElement;
const choices = window.secantViewChoices;

const prefs = createPrefs(choices, {
  root,
  atLeast: (px) => window.matchMedia(`(min-width: ${px}px)`).matches,
  storage: () => window.localStorage,
  changed: () => window.dispatchEvent(new Event(VIEW_CHOICE_EVENT)),
});

for (const { from } of Object.values(choices)) {
  window.matchMedia(`(min-width: ${from}px)`).addEventListener("change", prefs.refresh);
}
window.addEventListener("storage", prefs.refresh);

// A button for a choice (`data-choice`): with `data-value` it chooses that
// value and is pressed while it is in effect, without it it switches between
// the two, and is expanded while the first is in effect.
const ViewChoice = {
  mounted() {
    const { choice, value } = this.el.dataset;
    this.sync = () => {
      const now = prefs.get(choice);
      if (value) this.el.setAttribute("aria-pressed", String(now === value));
      else this.el.setAttribute("aria-expanded", String(now === choices[choice].values[0]));
    };
    this.el.addEventListener("click", () => (value ? prefs.set(choice, value) : prefs.toggle(choice)));
    window.addEventListener(VIEW_CHOICE_EVENT, this.sync);
    this.sync();
  },
  updated() {
    this.sync();
  },
  destroyed() {
    window.removeEventListener(VIEW_CHOICE_EVENT, this.sync);
  },
};

// The whole document goes to fullscreen, so messages still show and moving to
// another system keeps it. CSS hides the top bar.
const Fullscreen = {
  mounted() {
    this.sync = () =>
      this.el.setAttribute("aria-pressed", String(document.fullscreenElement !== null));
    this.el.addEventListener("click", () => {
      const done = document.fullscreenElement ? document.exitFullscreen() : root.requestFullscreen();
      done.catch(() => {});
    });
    document.addEventListener("fullscreenchange", this.sync);
    this.sync();
  },
  updated() {
    this.sync();
  },
  destroyed() {
    document.removeEventListener("fullscreenchange", this.sync);
  },
};

// The block kept in view above the body: its height, as --sv-bars-h on the
// document, is what drawings leave free. Every page with one sets it when it
// mounts, so it stays behind on the others.
const ViewBars = {
  mounted() {
    // not once the page is left: it is out of the document before `destroyed()`
    const measure = () => {
      if (this.el.isConnected) root.style.setProperty("--sv-bars-h", `${this.el.offsetHeight}px`);
    };
    measure();
    this.observer = new ResizeObserver(measure);
    this.observer.observe(this.el);
  },
  destroyed() {
    this.observer.disconnect();
  },
};

// The list of the rail keeps its scroll position from one system to the next.
// It is noted while scrolling: the list is out of the page by the time of
// `destroyed()`.
let railTop = 0;

const SystemRail = {
  mounted() {
    const list = this.el;
    const rail = list.closest("[popover]");
    const restore = () => {
      list.scrollTop = railTop;
      const current = list.querySelector("[aria-current=page]");
      if (!current) return;
      const box = list.getBoundingClientRect();
      const tab = current.getBoundingClientRect();
      if (tab.top < box.top) list.scrollTop -= box.top - tab.top;
      else if (tab.bottom > box.bottom) list.scrollTop += tab.bottom - box.bottom;
    };
    restore();
    // closed on a phone it has no size, and cannot scroll before it opens
    rail.addEventListener("toggle", (e) => e.newState === "open" && restore());
    list.addEventListener("scroll", () => (railTop = list.scrollTop), { passive: true });

    // opened over the page on a phone that is then turned
    this.wide = window.matchMedia("(min-width: 768px)");
    this.close = () => {
      if (rail.matches(":popover-open")) rail.hidePopover();
    };
    this.wide.addEventListener("change", this.close);
  },
  destroyed() {
    this.wide.removeEventListener("change", this.close);
  },
};

export const systemPageHooks = { ViewChoice, Fullscreen, ViewBars, SystemRail };
