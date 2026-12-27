# Proposal

## Why

With `fit-system-views` the drawing of a setup fills the screen, and everything else of the view is below it. To set a gas flow you scroll past the drawing; the reactor and the sample changer are folded away at the very end. What is below the drawing should be as close as the drawing itself.

## What Changes

- A view MAY be split into **pages**, for example *Overview | MFC groups | Reactor | Sample changer*. The header shows them as tabs, and one is on screen at a time.
- A tab has a **warning mark** while a module the page is about reports a warning or an error, so a fault is seen from any page.
- **No page scrolls**, nor does a view without pages. The service lays out what is higher than the window wider and shows it smaller until it fits, down to 50 %; below that it scrolls below the header. The switch between Fit and 100 % is there for it too. Panels in secant-systems use the width first, so that on a WQHD screen all of them have their natural size.
- The page is in the **address**, so it can be linked, and back and forward go through the pages. It works the same in the historical view, and the links between the two keep the page.
- Pages keep what was typed or edited in them, as a half-edited potentiostat queue, while another is on screen.
- The page of a part that the setup does not have has no tab.
- In secant-systems, the views of the abstraction layer, the hardware layer and the battery hotel slot get pages.

Views without pages work as before, and fit the window as well.

### Out of scope

- Pages for views without a drawing over panels (gas dosing, sample changer, a single potentiostat channel).
- Saving work by not updating pages that are not on screen. They cost what the same panels cost today below the drawing.
- Remembering the page per system, reordering tabs, or tabs inside a page.
- An alarm list, or marks on the rail of systems.

## Capabilities

### New Capabilities

- `system-view-pages`: pages of a system view: declaring them, the tabs, the fault mark, the address, fitting the window, and what is kept when switching.

### Modified Capabilities

- `system-view-widgets`: a choice in the colours of its members, and one that asks before it writes.
- `system-views`: a view gives either a body or pages.
- `system-view-fit`: what follows a drawing is fitted with it, and the switch is there for anything too high.

## Impact

- **secant-service**: `SystemView`, `Systems.view_body/1`, the contract check in `Systems.Build`, `SystemsLive.Show`, `NodeBrowserLive.System` and the history sources that hand it the body, `app.css`, the system views guide.
- **secant-systems**: three views get pages, and the panels of others move side by side. They need a service with this change: an older one refuses the definitions, since `SystemView` has no `pages` there, and keeps the ones it has. So the service is released first.
- No migration, no new query, no change to what is read from or written to nodes.
- Builds on `fit-system-views` and is archived after it.
