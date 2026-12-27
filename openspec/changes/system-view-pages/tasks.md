# Tasks

Tests run with `mix test`. Nothing here starts the app against the development database.

## 1. Declaring pages

- [x] 1.1 Add `pages` to `SystemView`, and `SystemView.Pages` with the pages of a view (one without a title for a body), those shown for a `sys`, the current one for a key, and the fault of a page; verify with unit tests for every scenario of "Faults on the tabs" and "Pages of absent parts", an offline role, a status that cannot be read, an unknown key, a part that left with its node, and a view whose other pages are all absent
- [x] 1.2 Check pages in `Systems.Build`: a body or pages, keys, titles, bodies and roles; verify with tests that each breach is refused with a message that names the definition
- [x] 1.3 Replace `Systems.view_body/1` by the pages of a match, in the live view and in the sources of the history; verify that the existing tests of both pass

## 2. Showing pages

- [x] 2.1 Render all pages with one shown, and the tabs with their marks in the header, in the live view, with `handle_params`; verify with LiveView tests for opening, switching, back to the first page, an unknown key, a reload of definitions on a page, a mark that appears and goes, a tab that appears with its part, a component that keeps its state, and a patch to the address of another system and of a distributed one
- [x] 2.2 The same in the historical view, with the page in every address it builds; verify with LiveView tests for scrubbing, interval and lanes on a page, a switch during playback, also of an older run with the whole interval, a page that is absent for a while, another run, a mark that follows the time, and the links between live and history
- [x] 2.3 Verify with a test of the rendered diff that a value update sends the widgets that changed and nothing of other widgets or tabs, a fault its tab and widgets, and a switch no body

## 3. Style and guide

- [x] 3.1 Add the CSS for tabs and scrolling pages, and let the rules for drawings ask about the page on screen
- [x] 3.2 Lay out the time chart again when it first gets a size, draw the x–y chart once it has one, and ignore a size of zero; verify in 4.2
- [x] 3.3 Describe pages in `guides/system-views.md`; the same shape is what the test system `PowerSupplyPages` has

## 4. Checks

- [x] 4.1 In secant-systems, branch `view-pages`: pages for the abstraction layer, the hardware layer and the battery hotel slot, with a test that every role whose status a view with pages reads is named by a page, and the helpers of the tests that take a view's body adapted; `mix precommit` with this service
- [x] 4.2 In a browser against a copy of the service with its own database and node discovery off, at 2560 × 1305, 1536 × 730 and 375 × 700: the drawing's page does not scroll, long pages scroll below the header, scroll position (not on the phone), typed text and queue draft are kept, charts on a page opened later have the right size and cursor, also when the address opened another page first, the Fit switch only on pages with a drawing, back and forward, phone; compare the size of the first load with before
- [x] 4.3 Run `mix precommit` and fix what it reports

## 5. No scrolling

- [x] 5.1 Fit pages and bodies to the window, with the Fit switch for them; verify the choice of the scale with unit tests
- [x] 5.2 In secant-systems, lay out panels by the width there is, and give the queue of the potentiostat a height of its own
- [x] 5.3 Fill the window: as few columns as fit, plots that take the height that is left, rows of equally high panels; verify the choice with unit tests, and that no row is ragged in 5.5
- [x] 5.4 A choice in the colours of its members, for the gases of the mass flow controllers, and technique parameters that scroll in their panel; verify with tests of both, and with 60 parameters in 5.5
- [x] 5.5 In a browser, live and historical, at 2560 × 1305, 1920 × 950 and 1536 × 730: no page scrolls, all are at 100 % on the largest, the scale is stable while values update, the tooltip of a chart is beside the pointer, typed text is kept, 100 % and back, phone; in Chrome and Firefox
