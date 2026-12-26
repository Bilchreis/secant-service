# Tasks

Work starts from the prototype branch `rfc-110-distributed-systems`. Tasks marked *(review)* have code there: check it against the specs, fix what differs and complete the tests. Load the `daisyui` skill before changing markup or CSS.

## 1. Base

- [x] 1.1 Rebase the prototype branch (checked out in the main working directory) onto `main` and restore `openspec/specs/system-views/spec.md` to the version on `main`; verify with `git diff main -- openspec/specs` being empty and the existing test suite passing.

## 2. Assembly

- [x] 2.1 *(review)* `SecantService.Systems.Distributed`: grouping by root, merging by role, the kinds of conflict, case-only differences, one node per equipment id, the size limit; verify that `test/secant_service/systems/distributed_test.exs` has a test for each scenario of the first six requirements of `distributed-systems` that concerns assembling.
- [x] 2.2 Add a test with two unrelated nodes that both declare a complete system of one name: the reason names both nodes and modules, and matching each node's own part still gives its view.
- [x] 2.3 Of several nodes with one equipment id, let a connected one contribute; verify with an assembly test and one of the process in which the first node disconnects and reconnects.

## 3. Process and shared subscription

- [x] 3.1 Move the subscription to the client PubSub, with monitor and retry, out of `SystemNav.Cache` into a helper; verify that the existing cache tests pass unchanged.
- [x] 3.2 *(review)* `SecantServiceWeb.DistributedSystems` on that helper: reads per session in tasks, ETS, missing nodes, broadcasts; verify with tests for a slow node, a node leaving and returning with and without its part, the last node leaving, and a restart of the node runtime.

## 4. Marking disconnected nodes and per-role writing

- [x] 4.1 *(review)* `data-offline` in the value, status, writing, command, sparkline and SVG widgets and its CSS; verify with widget tests for live, disconnected and historical, and that a value both stale and disconnected shows the disconnected mark.
- [x] 4.2 Add the mark to the plot and x–y plot widgets without reloading or changing the plot; verify with a widget test and a live view test that disconnects and reconnects the node.
- [x] 4.3 Add `writable?/2` next to `offline?/2` for bodies and components; verify with tests for one node, for one of two nodes disconnected, and for a historical view.
- [x] 4.4 Describe the mark and both functions in `guides/system-views.md`, saying that `sys.writable?` is not enough for a role; verify that the guide's example compiles in a test definition.

## 5. Absent parts

- [x] 5.1 `expected` in `SecantServiceWeb.SystemView`, with `expected/1`, `optional/1`, `at/2` and `merge/1`, and in matching and reading like `optional`; verify with tests for the new scenarios of "A view of a system definition", and that definitions without `expected`, compiled or loaded from the directory, match as before.
- [x] 5.2 Remember in `DistributedSystems` which role paths each contributing node provided; verify with a test for a node that left, one that returned without the role, and a role no node ever provided.
- [x] 5.3 One function for the state of a role or role path, and the faint and missing looks in all widgets, HTML and SVG, in both themes; verify with widget tests for every state of the design's table, live and historical, and that an absent role's plot loads nothing.
- [x] 5.4 `sv_part` for HTML and SVG, with one mark per part; verify with tests for an optional and an expected part, and for a part of which one role is there.
- [x] 5.5 The header's note on missing parts, live and historical, and the page of a view that cannot open naming the required roles; verify with live view tests in which the missing node connects while each page is open.
- [x] 5.6 Describe the states, `sv_part` and when to declare a role as required, expected or optional in `guides/system-views.md`; verify that its example compiles in a test definition.
- [x] 5.7 Look at a synoptic test view with all four states side by side in the light and dark theme; verify that the faint part can still be made out and that the missing one is seen first.

## 6. Live view over several nodes

- [x] 6.1 *(review)* Plot updates that name their node (`PlotCache`, `Topics`); verify that existing subscribers get the same messages as before, with `test/secant_service/plot_cache_test.exs`.
- [x] 6.2 *(review)* Context with a node per role, and `SystemsLive.Show` for `/systems/distributed/…`: values, plots, acquisitions, writes and commands by role; verify with live view tests in which both nodes have a module of the same name.
- [x] 6.3 *(review)* Joining, leaving, connecting and changing nodes while the page is open; verify with a test that keeps a typed setpoint while another node joins, and one that sends a forged write to a disconnected node's role.
- [x] 6.4 On the page of a system that has no view, or whose parts do not fit, show the missing nodes or the reasons; verify with a test for each.
- [x] 6.5 Redirect from a node's part, and from a subsystem only the part contains, to the assembled system when a page is opened; on an open page show a link instead. Verify with tests for each scenario of "A node's part leads to the assembled system".
- [x] 6.6 Document distributed systems in `guides/system-views.md`: how to declare parts, unique root names, a second root for the view of one node, what is not checked, no history yet; verify that each statement matches a requirement of `distributed-systems`.
- [x] 6.7 *(council)* Name the session in every write and command and refuse another one's, also for controls of a view's own; keep drafts while the view cannot open; cancel waiting writes of a node that dropped out; read slow nodes again; verify with a live view test for each.

## 7. Links to subsystems

- [x] 7.1 Put the addresses of subsystems with a view into the context, for live, distributed and historical views, and add the function a body calls; verify with tests for each scenario of "A body can link to its subsystems", and that the historical address keeps the chosen time.
- [x] 7.2 Document it in `guides/system-views.md` with a link in a body; verify with a live view test that follows such a link.

## 8. Systems page, tabs and dashboard

- [x] 8.1 *(review)* Systems page: a distributed system once with its nodes, missing nodes and reasons, and rejected parts with their nodes; verify with tests for the new scenarios of "The Systems page".
- [x] 8.2 *(review)* Tabs: one per distributed system and per system of a node's own, none for parts, and shared subsystems under the node's own system. The prototype adds a tab for a part on screen: keep that only for a page that was open before the system was assembled; verify with tests for the new scenarios of `system-view-navigation`, including that the tabs are in the first render.
- [x] 8.3 The button in the dashboard's node header in parts, updated when the distributed systems change, and the links in its list of systems leading to the assembled system; verify with dashboard tests for each scenario of "The dashboard leads to a node's own and its distributed systems".

## 10. Final checks

- [x] 10.1 With the dev server restarted by or in agreement with the user, open the hotel and a slot of the three SOTEX simulation nodes, stop one node and start it again; verify the button's parts on the dashboard, that no tab disappears when switching, the marks, the missing node and the return without a reload.
- [x] 10.2 Run `mix precommit` and fix what this change adds. Credo already reports findings on `main`; there must be no new ones.

## Workflow follow-up

- The secop-checker pin stays on the branch `rfc-110-distributed-systems` for as long as this is an experiment (decided by the user). Merge the checker and pin the merged revision only once distributed systems are part of the SECoP specification, and before this goes into a release.
- In sotex-potentiostats: declare a system of its own on each device node next to the hotel. Bring back `BatteryHotelTemperatureControl` and `BatteryHotelPressureControl`, which the prototype branch removed, and add one for the potentiostats. Their local names must be unique in the deployment.
- In secant-systems: give these systems views. There are none yet.
- In secant-systems: declare the parts a complete setup has as expected (in `BatteryHotelSlot` pressure and temperature, in `BatteryHotel` all parts of the slots), and tie the parts of the synoptic drawings to their roles with `sv_part` instead of leaving them out (`BatteryHotel`, `BatteryHotelSlot`, the ROCK-IT drawings). Test each view with every expected role left out in turn.
- In secant_client: let `change` and `execute_command` take the session they are meant for and check it where the request is sent. The page checks right before, which leaves a moment in between, as on single-node pages.
- Live x–y plots with as-of pairing over two nodes can pair a point with an older x, or drop it, when the nodes' batches arrive in the other order, until the plot loads again.
- Next change: a historical view of a distributed system.
- In secant-systems: replace `HZB.Systems.SubsystemLinks` with the new function, and use `writable?/2` in the potentiostat's queue editor and controls.
- Report back to RFC-110: conflicts between unrelated nodes with one root name, and nodes missing on a cold start.
