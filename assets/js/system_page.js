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

// The landing page is a controller template. Use the same controls there and
// after LiveView navigation, without requiring a mounted LiveView hook.
function syncAppearance() {
  root.toggleAttribute("data-dev", prefs.get("advanced") === "on");
  document.getElementById("advanced-toggle")?.setAttribute("aria-checked", String(prefs.get("advanced") === "on"));
  for (const button of document.querySelectorAll("[data-phx-theme]")) {
    button.setAttribute("aria-pressed", String(button.dataset.phxTheme === (root.dataset.theme || "system")));
  }
}

document.addEventListener("click", (event) => {
  if (event.target.closest("#advanced-toggle")) prefs.toggle("advanced");
  const theme = event.target.closest("[data-phx-theme]");
  if (theme) theme.dispatchEvent(new CustomEvent("phx:set-theme", { bubbles: true }));
});
window.addEventListener("phx:set-theme", syncAppearance);
window.addEventListener("phx:page-loading-stop", syncAppearance);
window.addEventListener("storage", syncAppearance);
window.addEventListener(VIEW_CHOICE_EVENT, syncAppearance);
syncAppearance();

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

// A select that asks before its choice is written (`data-question`; with
// `data-confirm`, phoenix_html would ask at the click that opens it). A choice
// is an `input` and a `change` event, which LiveView hears on the window.
const ConfirmChoice = {
  mounted() {
    let asked = false;
    let refused = false;
    this.choose = (event) => {
      // LiveView takes a `change` without an `input` before it too
      if (event.type === "input" || !asked) {
        const chosen = this.el.selectedOptions[0]?.text.trim() ?? "";
        refused = !window.confirm(this.el.dataset.question.replace("%{option}", () => chosen));
        if (refused) for (const option of this.el.options) option.selected = option.defaultSelected;
      }
      asked = event.type === "input";
      if (refused) event.stopPropagation();
    };
    this.el.addEventListener("input", this.choose);
    this.el.addEventListener("change", this.choose);
  },
  // the select stays when a definition no longer has the question
  destroyed() {
    this.el.removeEventListener("input", this.choose);
    this.el.removeEventListener("change", this.choose);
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
const PLAIN = { columns: null, scale: 1, grow: 1, tall: false, fits: false, failed: null };
let fitted = null;
let layout = PLAIN;
let shownPage = null;
let shownIn = null;

// How many columns the page's grid has at a layout: fewer than it was given
// where the window is too narrow for them. Without one, nothing.
function columnsOf(content) {
  const grid = content.querySelector(".sv-grid");
  if (!grid) return "";
  const tracks = getComputedStyle(grid).gridTemplateColumns.split(" ");
  return tracks.filter((track) => parseFloat(track) > 0).length;
}

function showLayout(content, { columns, scale, grow }, height = 0) {
  root.toggleAttribute("data-sv-shrunk", scale < 1);
  root.style.setProperty("--sv-shrink", scale);
  root.style.setProperty("--sv-shrink-gap", `${Math.floor(height * (scale - 1))}px`);
  root.style.setProperty("--sv-grow", grow);
  // a little less than its share, for the gaps: of the grid that uses it
  root.style.setProperty("--sv-col", columns ? `calc(${100 / columns}% - 1rem)` : "0px");
  // for the panel left over in the last row, which would hold columns open
  root.removeAttribute("data-sv-columns");
  root.setAttribute("data-sv-columns", columnsOf(content));
}

// What is left on <html> once the page is gone.
function resetLayout() {
  layout = PLAIN;
  fitted = shownPage = null;
  for (const name of ["shrunk", "columns", "tall", "fitted"]) root.removeAttribute(`data-sv-${name}`);
  for (const name of ["shrink", "shrink-gap", "grow", "col"]) root.style.removeProperty(`--sv-${name}`);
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
    [room, wide.matches, prefs.get("scale"), content.offsetWidth, content.offsetHeight].join();
  if (page === shownPage && fitted === state()) return;

  // trying lower plots would move a page that scrolls
  const { scrollTop } = page;
  const heightAt = (tried) => {
    showLayout(content, tried);
    return content.offsetHeight * tried.scale;
  };
  // at another size of the window a scale may fit where none did; with the
  // page's own scroll bar, which comes and goes, it is the same size
  const size = [room, page.offsetWidth].join();
  const was = page === shownPage ? { ...layout, failed: size === shownIn ? layout.failed : null } : null;
  shownPage = page;
  shownIn = size;
  layout = wide.matches ? bestLayout(heightAt, room, prefs.get("scale") === "fit", was) : PLAIN;

  showLayout(content, layout);
  showLayout(content, layout, content.offsetHeight);
  root.toggleAttribute("data-sv-tall", layout.tall);
  root.toggleAttribute("data-sv-fitted", layout.fits);
  if (page.scrollTop !== scrollTop) page.scrollTop = scrollTop;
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
    // the bar goes in fullscreen, which gives a page room but no other size
    const bar = document.getElementById("app-top-bar");
    if (bar) this.observer.observe(bar);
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
    if (this.el === shownPage) resetLayout();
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

export const systemPageHooks = { ViewChoice, ConfirmChoice, Fullscreen, ViewBars, FitPage, SystemRail };
