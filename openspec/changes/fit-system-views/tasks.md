# Tasks

Tests run with `mix test`. LiveView tests see the markup only; what CSS, hooks and the browser do is checked in group 6, in a browser against a copy of the service with its own database and node discovery off. Nothing here starts the app against the development database.

## 1. Choices of the browser

- [x] 1.1 Add `assets/js/view_prefs.mjs`: the choice in effect from the stored one and the window's width, changing and storing it, and following a breakpoint without a choice; add its test to the `node --test` list in `.github/workflows/ci.yml` and verify that it passes, with cases for an unknown stored value, storage that throws, and the first change on a window with each default
- [x] 1.2 Define the choices and set both attributes in the root layout's inline script before the first paint, guarded and with known values only; verify with a node test that runs the script and compares the outcome with the module's
- [x] 1.3 Add the `ViewChoice` hook for the buttons; verify in 6.2 that the first click acts and the `aria` state is right after updates

## 2. The rail

- [x] 2.1 Add the grouping of `SystemNav.tabs/2`, the order of the groups and the common address; verify with unit tests for the scenarios of "Order of the tabs" and "Groups of the rail", with two distributed systems at once and with nodes without an equipment id
- [x] 2.2 Add the short name of a system; verify with unit tests for `potentiostat_channel1`, `abstraction_layer`, a name of one word, a path of a distributed system, and a name of symbols only
- [x] 2.3 Add `Nav.system_rail` with headings, tabs, connection state, current mark, the hint of online nodes, tooltip, and the list of nodes as `<details>` with an id from the tab's key; verify with component tests, moving those of `system_tabs`
- [x] 2.4 Use the rail in `SystemsLive.Show`, with and without a view on screen, and remove `system_tabs`; verify that `system_view_nav_live_test.exs`, `distributed_systems_live_test.exs` and `system_view_guide_live_test.exs` pass with the new structure
- [x] 2.5 Add the CSS for both forms, the button that switches, and the hook for the scroll position; verify in 6.2
- [x] 2.6 Make the rail a popover on phones, with its button in the header and in the box of a system that cannot open; verify with LiveView tests that both pages have a button whose `popovertarget` is the rail, and in 6.2

## 3. Fitting

- [x] 3.1 Add the `sv-fit` rules to `app.css` and the hook that publishes `--sv-bars-h`; use it in the live and the historical view; verify with LiveView tests that both pages have the hook on their sticky block, and in 6.1
- [x] 3.2 Add the Fit / 100 % switch to both headers, shown only when the body has a fitted drawing; verify with LiveView tests that it is there with its labels, and in 6.1 that it hides
- [x] 3.3 Describe `sv-fit`, `--sv-drawing-w`, the frame's 26 px and the recommended ratio of about 1.9:1 in "Drawings" of `guides/system-views.md`, and use the frame in the `BatterySlot` example, which `system_view_guide_live_test.exs` compiles and renders; verify that it passes
- [x] 3.4 Check the tooltips and pointer of a plot and a sparkline in a `foreignObject` at the scales 0.61 and 1.20 in a browser; correct the position in the charts if it is off, with a node test for the calculation

## 4. The header

- [x] 4.1 Make the first row of the live view's header one line, with the description cut off, and put missing parts, conflict and nodes in a row of their own; take the frame off a body with a fitted drawing; verify with LiveView tests, on `#system-header`, for the full description and the node
- [x] 4.2 Give the historical view's header the same row; verify that `system_history_live_test.exs` and `distributed_history_live_test.exs` pass

## 5. Fullscreen

- [x] 5.1 Add the button and its hook to both headers, hidden where fullscreen is not allowed, and the CSS that hides the top bar on system views; verify with LiveView tests that the button is there, and in 6.2

## 6. Checks

- [x] 6.1 With a script in a browser, at 2560 × 1305, 1920 × 945, 1536 × 730, 1280 × 720 and 375 × 700: measure the bottom edge of the drawing, its scale (`getScreenCTM`) and that the page does not scroll sideways, for a large drawing, a small one with a largest width and a body without a drawing, live and historical, fitted and at 100 %; compare with the table in design.md and look at screenshots in light and dark
- [x] 6.2 In the same browser: the first click on each button, `aria` state after updates, an open list of nodes while tabs move, the scroll position over a change of systems, the phone's rail with Escape and a tap beside it, a half-typed target over a change of size, keyboard use, fullscreen over a change of systems and to the dashboard, and no jump on a reload
- [x] 6.3 Run `mix precommit` and fix what it reports

## Workflow follow-up

- In secant-systems, branch `fit-drawings`: `sv-fit` and `--sv-drawing-w` on the frame in `HZB.Systems.View.drawing/1`. Without it the drawings there are not fitted.
- Archive this change after `group-and-close-nodes`, `distributed-systems`, `distributed-system-records` and `recordings-by-system`, whose requirements it modifies.
