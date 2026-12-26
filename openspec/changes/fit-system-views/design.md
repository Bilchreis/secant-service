# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- `SystemsLive.Show` renders `Nav.system_tabs`, a sticky header and the body in a padded section. `NodeBrowserLive.System` has no tabs, but a taller sticky block with header, interval bar and timeline.
- The bodies come from a definitions directory and are opaque to the page. Tailwind does not scan that directory, so what it can use is classes in `app.css`; `sv-float-feedback` is the precedent for behaviour switched on by a class.
- Drawings are an `<svg viewBox>` with HTML in `foreignObject`s. secant-systems puts them in one frame, `HZB.Systems.View.drawing/1`: a scrolling `<div>` around an `<svg>` with inline `width: 100%`, a `min-width` and sometimes a `max-width`.
- The view box can change while the page is open: parts appear with the modules the setup has.
- `Layouts.app` measures the top bar and publishes `--app-bar-h`.
- All pages concerned are in one live session, so `navigate` keeps the document.

Estimated scale of the two large drawings, with a 40 px header, and the default rail (240 px open, 56 px collapsed). Text in the drawings is 12 px at scale 1.

| Window (CSS px) | Rail | 1750 × 962 | 2000 × 870 |
|---|---|---|---|
| 2560 × 1305, WQHD | open | 1.24 | 1.13 |
| 2048 × 1017, WQHD at 125 % | open | 0.94 | 0.88 |
| 1920 × 945, 1080p | open | 0.86 | 0.81 |
| 1920 × 945, 1080p | collapsed | 0.86 | 0.92 |
| 1536 × 730, laptop | collapsed | 0.64 | 0.71 |
| 1536 × 864, the same in fullscreen | collapsed | 0.83 | 0.71 |

These are calculated, not measured; task 6.1 checks them.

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

The frame of a drawing has the class `sv-fit` and holds the `<svg>` as its child. With `width: 100%`, automatic height and a `max-height`, an `<svg>` with a view box keeps its ratio and centres its content by itself (`preserveAspectRatio`). So fitting is one rule:

    .sv-fit > svg { min-width: 0 !important;
                    max-height: max(320px, calc(100dvh - <bars> - <paddings>)); }

`!important` is needed against the frame's inline `min-width`, which stays for older services. The bars are `--app-bar-h`, and a new `--sv-bars-h` that a small hook on the sticky block of either page sets from its `offsetHeight`. It uses the height, not the position on screen, so scrolling never changes the size of the drawing. Both have a fallback for the first paint.

*Alternatives:* computing a scale in script and applying `transform`: it needs the view box, runs again on every patch, and keeps the untransformed size in the layout. Container queries: the height of the container would have to be fixed, which bodies with panels below the drawing do not allow. Locking the view to 16:9: a maximised window is wider than that, so it would waste room at the sides.

### Natural size from the frame

CSS cannot read a view box, so the frame states its width as `--sv-drawing-w` (`1750px`). At 100 % the rule is `width: var(--sv-drawing-w); min-width: 0; max-width: none; max-height: none`, and the frame scrolls. A frame without the property falls back to its present behaviour. As the property is rendered with the view box, it follows it.

100 % is the drawing's own unit rather than "full width, as today": today's rule makes a drawing *smaller* than its natural size on a laptop, which is where the switch is needed.

### State on the document, set before the first paint

The scale and the rail's form are attributes on `<html>` (`data-sv-scale`, `data-sv-rail`), absent when the user has not chosen. Defaults are media queries in CSS, so no script decides them. The theme works the same way: the inline script in the root layout sets the stored choice before the first paint, and LiveView never patches `<html>`. The `localStorage` accesses are in `try`.

The logic is in `assets/js/view_prefs.mjs` with node tests, like the other modules there. The inline script only restores the attributes.

*Alternative:* assigns on the LiveView with the choice sent on connect. The first render would not know it, so every page would open in the default form and jump.

Buttons change the attributes in the browser and keep `aria-pressed` and `aria-expanded` right after patches, with `JS.ignore_attributes` or by a hook that sets them again in `updated()`.

### Showing the switch only where it does something

`:has(.sv-fit)` on the page's root shows the Fit / 100 % switch. The server does not have to know what a body holds.

### Fullscreen of the document

`document.documentElement.requestFullscreen()`, rather than of the view's element: messages, tooltips and dropdowns outside the view stay visible, and `navigate` between views keeps it. The top bar is hidden by CSS while `<html>` is in fullscreen (`:fullscreen`) *and* the page holds a system view, so another page reached by a link has its bar. `--app-bar-h` then becomes 0 through the existing observer. Leaving by any way is covered as there is no state of our own. The button is hidden when `document.fullscreenEnabled` is false, as on iPhones.

### The rail

`SystemNav.tabs/2` keeps making the tabs. A new pure function puts them into groups by the first part of their key, orders the groups by their first tab, and says whether a group has one address. `Nav.system_rail` renders them. Keys and DOM ids of tabs stay, so tests and links keep working.

Both forms are in the same markup, and CSS shows one: collapsing needs no server and no second render. The short name is made on the server from the parts of the local name: the first letter of each word and a trailing number (`potentiostat_channel1` → `pc1`, `abstraction_layer` → `al`). It can be ambiguous (`gas_dosing`, `gas_dilution`), so the tooltip has the full name.

The nodes of a tab open as a `<details>` in the rail and not as a dropdown: the rail scrolls, and would cut off an absolutely placed panel. `phx-mounted={JS.ignore_attributes(["open"])}` keeps it open during updates. `member_dropdown/1` stays for the dashboard and the Systems page; the list itself, `member_list/1`, is shared.

The rail is `position: sticky` below the top bar with its own scrolling. Between systems LiveView replaces the page, so a hook stores the scroll position in `sessionStorage` and restores it on mount; when there is none it scrolls to the current tab.

On phones the same element is placed over the view, opened with a button in the header. This open state is not remembered.

*Alternatives:* a dropdown in the header takes no width, but hides the state of the other systems. One row of tabs that scrolls sideways still hides most of them.

### The header

One line with the name, reference, subsystem menu, missing parts, connection, links, scale and fullscreen. The description is cut off with an ellipsis and has its full text as a tooltip. The equipment id and address move into the tooltip of the connection mark, as the open rail shows them already. Missing parts, conflicts and the nodes of a distributed system may take more lines: they matter more than the drawing's size, and the measured height accounts for them.

The section around the body loses its border and most of its padding, which with a framed drawing is a box in a box.

### No database, query or payload changes

No migration and no query. The rail sends each tab once as before, plus a short name and a heading per group; the size per value update is unchanged, as neither fitting nor the rail depends on values.

## Risks / Trade-offs

- [Text in a fitted drawing is about 8 px on a laptop] → the 100 % switch and fullscreen. WQHD is the target by decision.
- [Browser zoom cannot enlarge a fitted drawing, as the window shrinks in CSS pixels as fast as the content grows; this is an accessibility loss] → 100 % follows browser zoom normally, and the switch is reachable by keyboard.
- [Small click targets when shrunk could lead to a wrong click on a control that writes] → nothing about writes changes, and 100 % is one click away. If it proves to be a problem, controls below a scale could be disabled in a later change.
- [Charts in a `foreignObject` get their pointer position in unscaled pixels in some browsers, so tooltips are off at a scale far from 1] → this exists today near scale 1, where it does not show. Task 3.4 checks it at 0.64 and 1.24 and corrects it in the charts if needed.
- [Charts scaled up look blurred, since their canvas keeps its natural resolution] → less than today on WQHD, where the drawing fills the width at about 1.4.
- [The scrollbar's appearance changes the width, which could make the header wrap and the size flip] → the fitted height does not depend on the width; `scrollbar-gutter: stable` on system views rules out the rest.
- [Two repositories] → the class is ignored by older services, and frames without it keep their behaviour, so neither release waits for the other.

## Migration Plan

Deploy the service, then release secant-systems with the class on its frame; the service picks up the directory without a restart. To roll back, deploy the version before: stored choices in browsers are then ignored.

`SystemNav` runs in no long-lived process, but its cache holds entries: the entries keep their shape, so a deployment does not depend on clearing it.
