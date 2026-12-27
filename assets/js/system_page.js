// The page of a system view: how its drawings fit the screen, its rail of
// systems, and fullscreen (see "Drawings" in guides/system-views.md).
import { bestLayout } from "./fit_page.mjs";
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
      if (!this.el.isConnected) return;
      root.style.setProperty("--sv-bars-h", `${this.el.offsetHeight}px`);
      fitPage();
    };
    measure();
    this.observer = new ResizeObserver(measure);
    this.observer.observe(this.el);
  },
  destroyed() {
    this.observer.disconnect();
  },
};

// The page on screen is fitted into the room that the bars leave: its panels
// in as few columns and its plots as high as fit; one that is too high in any
// case is laid out wider and shown smaller (./fit_page.mjs). The result is on
// <html>, outside the LiveView DOM, as one page is shown at a time.
const wide = window.matchMedia("(min-width: 48rem)");
const PLAIN = { columns: null, scale: 1, grow: 1, tall: false, fits: false };
let fitted = null;
let layout = PLAIN;
let shownPage = null;

function showLayout({ columns, scale, grow }, height = 0) {
  root.toggleAttribute("data-sv-shrunk", scale < 1);
  root.style.setProperty("--sv-shrink", scale);
  root.style.setProperty("--sv-shrink-gap", `${Math.floor(height * (scale - 1))}px`);
  root.style.setProperty("--sv-grow", grow);
  root.setAttribute("data-sv-columns", columns ?? "");
  // a little less than its share, for the gaps: of the grid that uses it
  root.style.setProperty("--sv-col", columns ? `calc(${100 / columns}% - 1rem)` : "0px");
}

function fitPage() {
  const page = document.querySelector(".sv-body:not([hidden])");
  const content = page?.querySelector(":scope > .sv-page-content");
  if (!content) return;

  const style = getComputedStyle(page);
  const room =
    parseFloat(style.maxHeight) -
    ["paddingTop", "paddingBottom", "borderTopWidth", "borderBottomWidth"].reduce(
      (sum, side) => sum + parseFloat(style[side]),
      0,
    );
  // what the last result depended on, and what it left
  const state = () =>
    [page.id, room, wide.matches, prefs.get("scale"), content.offsetWidth, content.offsetHeight].join();
  if (fitted === state()) return;

  const heightAt = (tried) => {
    showLayout(tried);
    return content.offsetHeight * tried.scale;
  };
  const was = page.id === shownPage ? layout : null;
  shownPage = page.id;
  layout = wide.matches ? bestLayout(heightAt, room, prefs.get("scale") === "fit", was) : PLAIN;

  showLayout(layout);
  showLayout(layout, content.offsetHeight);
  root.toggleAttribute("data-sv-tall", layout.tall);
  root.toggleAttribute("data-sv-fitted", layout.fits);
  fitted = state();
}

const FitPage = {
  mounted() {
    // its size changes with values and folded parts; next frame, as fitting
    // changes the size again
    this.observer = new ResizeObserver(() => {
      cancelAnimationFrame(this.frame);
      this.frame = requestAnimationFrame(fitPage);
    });
    this.observer.observe(this.el);
    this.observer.observe(this.el.querySelector(":scope > .sv-page-content"));
    this.hidden = this.el.hidden;
    if (!this.hidden) fitPage();
  },
  // a page that comes on screen, before it is painted
  updated() {
    if (this.hidden === this.el.hidden) return;
    this.hidden = this.el.hidden;
    if (!this.hidden) fitPage();
  },
  destroyed() {
    cancelAnimationFrame(this.frame);
    this.observer.disconnect();
  },
};
window.addEventListener("resize", () => fitPage());
window.addEventListener(VIEW_CHOICE_EVENT, () => fitPage());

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
    this.wide = window.matchMedia("(min-width: 48rem)");
    this.close = () => {
      if (rail.matches(":popover-open")) rail.hidePopover();
    };
    this.wide.addEventListener("change", this.close);
  },
  destroyed() {
    this.wide.removeEventListener("change", this.close);
  },
};

export const systemPageHooks = { ViewChoice, Fullscreen, ViewBars, FitPage, SystemRail };
