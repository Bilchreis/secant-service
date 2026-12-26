# Tasks

Tests run with `mix test`. Nothing here starts the app against the development database.

## 1. Choices of the browser

- [ ] 1.1 Add `assets/js/view_prefs.mjs`: reading, storing and applying the scale and the rail's form as attributes on `<html>`, working without storage; add its test to the `node --test` list in `.github/workflows/ci.yml` and verify that it passes, with cases for an unknown stored value and storage that throws
- [ ] 1.2 Restore both attributes in the root layout's inline script before the first paint; verify with a test that the rendered root layout reads the keys the module writes

## 2. The rail

- [ ] 2.1 Add the grouping of `SystemNav.tabs/2` by equipment id, the order of the groups and the common address; verify with unit tests for the scenarios of "Order of the tabs" and "Groups of the rail", for distributed systems and for nodes without an equipment id
- [ ] 2.2 Add the short name of a system; verify with unit tests for `potentiostat_channel1`, `abstraction_layer`, a name of one word, a path of a distributed system, and a name of symbols only
- [ ] 2.3 Add `Nav.system_rail` with headings, tabs, connection state, current mark and the list of nodes as `<details>`, in the open and the collapsed form; verify with component tests, moving those of `system_tabs`
- [ ] 2.4 Use the rail in `SystemsLive.Show`, with and without a view on screen, and remove `system_tabs`; verify that `system_view_nav_live_test.exs`, `distributed_systems_live_test.exs` and `system_view_guide_live_test.exs` pass with the new structure, and add a test that an open list of nodes keeps its mark while the page updates
- [ ] 2.5 Add the CSS for both forms with their defaults by width, the button that switches, and the hook that keeps the scroll position; verify with LiveView tests for the button's label and state
- [ ] 2.6 Place the rail over the view on phones, with the button in the header, closing on a choice, Escape and a tap beside it; verify with a LiveView test for the button and its `aria-controls`

## 3. Fitting

- [ ] 3.1 Add the `sv-fit` rules to `app.css` for the fitted and the natural size, the lower limit and the default on phones, and the hook that publishes `--sv-bars-h` from the sticky block; use it in the live and the historical view; verify with LiveView tests that both pages have the hook on their sticky block
- [ ] 3.2 Add the Fit / 100 % switch to both headers, shown only when the body has a fitted drawing; verify with LiveView tests that it is there and has its labels
- [ ] 3.3 Describe `sv-fit`, `--sv-drawing-w` and the recommended ratio of about 1.9:1 in "Drawings" of `guides/system-views.md`, with an example; verify that `system_view_guide_live_test.exs`, which runs the guide's examples, passes
- [ ] 3.4 Check the tooltips and pointer of a plot and a sparkline in a `foreignObject` at the scales 0.64 and 1.24, in Chrome and Firefox, on a static page in the scratch directory with the built assets; correct the position in the charts if it is off, with a node test for the calculation

## 4. The header

- [ ] 4.1 Make the live view's header one line, with the description cut off and the address in the tooltip of the connection mark, and take the outer frame off the body; verify with LiveView tests that the full description and the address are still in the page
- [ ] 4.2 Do the same for the header of the historical view as far as it applies; verify that `system_history_live_test.exs` and `distributed_history_live_test.exs` pass

## 5. Fullscreen

- [ ] 5.1 Add the button to both headers, hidden where fullscreen is not allowed, and the CSS that hides the top bar on system views; verify with LiveView tests that the button is there and that other pages do not have what hides the bar

## 6. Checks

- [ ] 6.1 Check the running dev server (user-managed; do not start it) with the `run-app` skill, with a definitions directory whose drawing frame has the class: `abstraction_layer` and `hardware_layer` at 2560 × 1305, 1920 × 945, 1536 × 730 and 375 × 700, live and historical, fitted and at 100 %, rail open and collapsed, light and dark, by keyboard, and in fullscreen including a switch of systems; compare the scales with the table in design.md, and verify with screenshots
- [ ] 6.2 Check there that a reload and a switch of systems show no jump of the rail or the drawing, and that a half-typed target survives switching the size; do not send any write to a node without asking the user
- [ ] 6.3 Run `mix precommit` and fix what it reports

## Workflow follow-up

- In secant-systems, as a change of its own: put `sv-fit` and `--sv-drawing-w` on the frame in `HZB.Systems.View.drawing/1`. Without it the drawings are not fitted. Task 6.1 needs it as a local edit or branch.
- Archive this change after `group-and-close-nodes`, `distributed-systems`, `distributed-system-records` and `recordings-by-system`, whose requirements it modifies.
