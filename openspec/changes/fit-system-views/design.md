# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- `SystemsLive.Show` renders `Nav.system_tabs`, a sticky header and the body in a padded section. `NodeBrowserLive.System` has no tabs, but a taller sticky block with header, interval bar and timeline.
- The bodies come from a definitions directory and are opaque to the page. Tailwind does not scan that directory, so what it can use is classes in `app.css`; `sv-float-feedback` is the precedent for behaviour switched on by a class.
- Drawings are an `<svg viewBox>` with HTML in `foreignObject`s. secant-systems puts them in one frame, `HZB.Systems.View.drawing/1`: a scrolling `<div>` around an `<svg>` with inline `width: 100%`, a `min-width` and sometimes a `max-width`.
- The view box can change while the page is open: parts appear with the modules the setup has.
- `Layouts.app` measures the top bar and publishes `--app-bar-h`.
- All pages concerned are in one live session, so `navigate` keeps the document.

Scale of the two large drawings with the rail in its default form, from the sizes below. Text in the drawings is 12 px at scale 1.

| Window (CSS px) | Rail | 1750 × 962 | 2000 × 870 |
|---|---|---|---|
| 2560 × 1305, WQHD | open | 1.20 | 1.13 |
| 2048 × 1017, WQHD at 125 % | open | 0.91 | 0.88 |
| 1920 × 945, 1080p | open | 0.83 | 0.81 |
| 1536 × 730, laptop | collapsed | 0.61 | 0.67 |
| 1536 × 864, the same in fullscreen | collapsed | 0.80 | 0.71 |

## Goals / Non-Goals

**Goals:**

- Fitting without a server round trip, and without the server knowing the window.
- No flicker on load or when switching systems.
- Definitions made before keep working; new ones work on an older service.

**Non-Goals:**

- A general layout system for view bodies. Pages come with the next change.
- Reflowing a drawing for small screens.

## Decisions

### Fit with CSS; script only measures the bars

The frame of a drawing has the class `sv-fit` and holds the `<svg>` as its child. With `width: 100%`, automatic height and a `max-height`, an `<svg>` with a view box keeps its ratio and centres its content by itself (`preserveAspectRatio`). So fitting is one rule, tried in Chrome at the sizes above:

    [data-sv-scale=fit] .sv-fit > svg {
      min-width: 0 !important;
      max-height: max(320px, calc(100dvh - var(--app-bar-h) - var(--sv-bars-h) - 3.25rem));
    }

`!important` is needed against the frame's inline `min-width`, which stays for older services. The 320 px are the least *height available*; the width can still make the drawing lower.

What the height is made of, on both pages:

| Part | Size |
|---|---|
| top bar | `--app-bar-h`, measured by the existing hook |
| sticky block (live: header; history: header, interval, timeline) | `--sv-bars-h`, its `offsetHeight` |
| padding of `main` above and below, and the gap below the sticky block | 3 × 8 px, as `main` holding a system view gets less padding |
| padding and border of the frame | 26 px, stated in the guide |

A hook on the sticky block sets `--sv-bars-h` on `<html>`, where patches do not reach it. The hook uses the height, not the position on screen, so scrolling never changes the size of the drawing. Every page that reads the property sets it when it mounts, before painting, so it is not removed. Before that, a fallback per page applies: 2.75rem live, 15rem in the history, and 3.25rem for the top bar. The observer of a page that was left does not write: LiveView takes the element out before `destroyed()`.

The column beside the rail needs `min-width: 0`, or a drawing at its natural size would widen the page.

*Alternatives:* computing a scale in script and applying `transform`: it needs the view box, runs again on every patch, and keeps the untransformed size in the layout. Container queries: the height of the container would have to be fixed, which bodies with panels below the drawing do not allow. Locking the view to 16:9: a maximised window is wider than that, so it would waste room at the sides.

### Natural size from the frame

CSS cannot read a view box, so the frame states its width as `--sv-drawing-w` (`1750px`). It is part of taking part in fitting. As it is rendered with the view box, it follows it.

    [data-sv-scale=full] .sv-fit[style*="--sv-drawing-w"] > svg {
      width: var(--sv-drawing-w) !important;
      min-width: 0 !important; max-width: none !important;
    }

The inline styles of the `<svg>` need the `!important`. The attribute selector keeps a frame without the property as its inline styles have it, instead of resetting its width.

100 % is the drawing's own unit rather than "full width, as today": today's rule makes a drawing *smaller* than its natural size on a laptop, which is where the switch is needed.

### State on the document, set before the first paint

The scale and the rail's form in effect are attributes on `<html>` (`data-sv-scale="fit|full"`, `data-sv-rail="open|collapsed"`): the stored choice, or the default for the window's width. LiveView never patches `<html>`. A small guarded inline script in the root layout sets them before the first paint, as the theme does. It also defines the choices (key, attribute, values, breakpoint) as `window.secantViewChoices`, so there is one definition. `assets/js/view_prefs.mjs` changes them, and follows the window crossing a breakpoint as long as there is no choice. Both ask `matchMedia`, so they agree with the CSS at the breakpoint. The node test runs the script out of the layout and compares its outcome with the module's.

So CSS, the buttons and their `aria` state all read one attribute, and there is no default in a media query that a script would have to mirror.

One hook, `ViewChoice`, serves the buttons: it changes the choice on a click, and sets `aria-pressed` or `aria-expanded` when mounted, updated and when the choice changes.

*Alternative:* assigns on the LiveView with the choice sent on connect. The first render would not know it, so every page would open in the default form and jump.

### Showing the switch only where it does something

`:has(.sv-fit)` on the page's root shows the Fit / 100 % switch. The server does not have to know what a body holds.

### Fullscreen of the document

`document.documentElement.requestFullscreen()`, rather than of the view's element: messages, tooltips and dropdowns outside the view stay visible, and `navigate` between views keeps it. CSS hides the top bar with `html:fullscreen:has(.sv-page)`, so a page that is no system view has its bar. `--app-bar-h` then becomes 0 through the existing observer. Leaving in any way is covered, as there is no state of our own. A small hook on the button asks for fullscreen and follows `fullscreenchange` for its `aria-pressed`, and removes that listener when destroyed. Where `document.fullscreenEnabled` is false, as on iPhones, an attribute on `<html>` hides the button.

### The rail

`SystemNav.tabs/2` keeps making the tabs. A new pure function puts them into groups: by the first part of their key, but a distributed system by its whole key, as all of these share the first part. It orders the groups by their first tab, and says whether a group has one address. A node without an equipment id has its address as the heading and no second line; a distributed system has its number of nodes on the tab and no address. Keys and DOM ids of tabs stay, as do the hint how many nodes are online and the tooltip that names the node a tab opens.

Both forms are in the same markup, and CSS shows one: collapsing needs no server and no second render. The collapsed form hides the full text visually only, so it stays the link's name for screen readers, and shows the short name with `aria-hidden`. The short name is made on the server: the first letter of each word and a trailing number (`potentiostat_channel1` → `pc1`, `abstraction_layer` → `al`), and of a single word its first three letters. It can be ambiguous (`gas_dosing`, `gas_dilution`), so the tooltip has the full name.

The nodes of a tab open as a `<details>` in the rail and not as a dropdown: the rail scrolls, and would cut off an absolutely placed panel. Its id comes from the tab's key, which does not change with the node shown, so it stays with its tab when tabs move, and `JS.ignore_attributes(["open"])` keeps it open during updates. `member_dropdown/1` stays for the dashboard and the Systems page; the list itself, `member_list/1`, is shared.

The rail is `position: sticky` below the top bar, `align-self: start`, with its own scrolling. LiveView replaces the page between systems and does so before a hook's `destroyed()`, so a hook keeps the scroll position in a module variable from the `scroll` event, restores it when mounted and, as a closed popover has no size, when the rail opens on a phone, and then moves the current tab into sight if it is not.

On phones the same element is a popover (`popover` attribute, opened by `popovertarget`), always in its open form. The browser then gives closing with Escape or a tap beside it, the focus returning to the button, and the button's expanded state, without a script; whether it is open is no attribute, so patches do not close it; and a new page starts with it closed. On wider windows CSS shows the element in the page although it is not opened. The button is in the header, and in the box that says why a system cannot open.

*Alternatives:* a dropdown in the header takes no width, but hides the state of the other systems. One row of tabs that scrolls sideways still hides most of them.

### The header

A first row that does not wrap in windows from 1280 px (where name, reference and node are cut off if they are long): name, reference, subsystem menu, description, node, connection, links, scale and fullscreen. The description takes what is left and is cut off with an ellipsis by CSS, so screen readers still get all of it, and has a tooltip. The node stays visible, as the collapsed rail does not show it. Missing parts, conflicts and the nodes of a distributed system come in a second row, only when there are any: they matter more than the drawing's size, and the measured height accounts for them.

The section around the body loses its border and padding when the body holds a fitted drawing (`:has(.sv-fit)`), which would be a box in a box. Other bodies keep it.

### No database, query or payload changes

No migration and no query. The rail sends each tab once as before, plus a short name and a heading per group; the size per value update is unchanged, as neither fitting nor the rail depends on values.

## Risks / Trade-offs

- [Text in a fitted drawing is about 8 px on a laptop] → the 100 % switch and fullscreen. WQHD is the target by decision.
- [Browser zoom cannot enlarge a fitted drawing, as the window shrinks in CSS pixels as fast as the content grows; this is an accessibility loss] → 100 % follows browser zoom normally, and the switch is reachable by keyboard.
- [Small click targets when shrunk could lead to a wrong click on a control that writes] → nothing about writes changes, and 100 % is one click away. If it proves to be a problem, controls below a scale could be disabled in a later change.
- [Charts in a `foreignObject` get their pointer position in unscaled pixels in some browsers, so tooltips are off at a scale far from 1] → checked in Chrome at 0.61, 1 and 1.2: the value under the pointer and the place of the tooltip are right, for tooltips in the chart and in `<body>`. Not checked in Firefox.
- [Charts scaled up look blurred, since their canvas keeps its natural resolution] → less than today on WQHD, where the drawing fills the width at about 1.4.
- [The scrollbar's appearance changes the width, which could make the header wrap and the size flip] → the fitted height does not depend on the width; `scrollbar-gutter: stable` on `html:has(.sv-page)` rules out the rest.
- [Two repositories] → the class is ignored by older services, and frames without it keep their behaviour, so neither release waits for the other.

## Migration Plan

Deploy the service, then release secant-systems with the class on its frame; the service picks up the directory without a restart. To roll back, deploy the version before: stored choices in browsers are then ignored.

`SystemNav` runs in no long-lived process, but its cache holds entries: the entries keep their shape, so a deployment does not depend on clearing it.
