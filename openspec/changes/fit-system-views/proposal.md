# Proposal

## Why

With many systems running, the live view spends a third of a 1080p window on lists and headers before the drawing starts: 15 systems wrap into three rows of tabs. The drawing itself is scaled to the width only, so its lower part is always below the fold. A synoptic view is for seeing the whole setup at once, and today nobody can.

## What Changes

- The rows of system tabs above the live view become a **rail** at its left: systems grouped by node, with their connection state. It can be collapsed to a narrow strip, and scrolls by itself when there are many systems.
- The header of the live view becomes **one slim line**; what does not fit in it moves to a tooltip.
- A drawing in a system view is **fitted to the space left on the screen**, in width and height, keeping its own aspect ratio. The design target is a maximised browser on WQHD (2560 × 1440); lower resolutions shrink the same drawing.
- A **Fit / 100 %** switch shows the drawing at its natural size instead, for reading and operating it on small screens.
- A **fullscreen** button hides the browser's and the service's own bars.
- Fit, 100 % and fullscreen also work in the historical view.
- The browser remembers the rail's state and the scale.
- A drawing takes part by a class on its frame. Views that do not use it look as before.

### Out of scope

- Splitting a view into pages or tabs: what is below a drawing now stays below it. This is the planned next change.
- Fitting views without a drawing, such as the potentiostat queue and tables.
- Redrawing or enforcing an aspect ratio for existing drawings.
- Panning, pinch zoom or free zoom levels.
- The dashboard's node list and the Systems page.
- A rail in the historical view, which has no system tabs today.

## Capabilities

### New Capabilities

- `system-view-fit`: how a system view uses the screen: fitting drawings to it, the natural size, fullscreen, and the slim header.

### Modified Capabilities

- `system-view-navigation`: the system tabs move from rows above the header to a rail grouped by node, with its own order, collapsed form and small-screen form; the nodes of a tab are listed in the rail instead of a dropdown.

## Impact

- **secant-service**: `SystemsLive.Show`, `NodeBrowserLive.System`, `SystemViewComponents.SystemNav`, `SystemNav.tabs/2`, `Layouts` and its root layout, `app.css`, `app.js`, the system views guide, and the tests that look for the tabs.
- **secant-systems** (another repository): its drawing frame, `HZB.Systems.View.drawing/1`, needs the class and the drawing's natural width. Until that is released, its drawings look as before and only the rail and the header take effect. The two can be released in either order.
- No database migration, no new query, no change to node connections, recording or the way views are declared.
- The changes `group-and-close-nodes`, `distributed-systems`, `distributed-system-records` and `recordings-by-system` are not archived yet and also change `system-view-navigation`. This one builds on them and has to be archived after them.
