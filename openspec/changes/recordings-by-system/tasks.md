# Tasks

Tests run with `mix test`. Nothing here starts the app against the development database.

## 1. Main navigation and icon

- [x] 1.1 Order the main navigation Dashboard, Systems, Recordings in `Layouts`; verify with a test of the order of `#nav-dashboard`, `#nav-systems`, `#nav-browse`
- [x] 1.2 Add the `system_icon` component with an optional number of nodes and its label; verify with a component test with and without the number
- [x] 1.3 Return the number of nodes with the names from `DistributedSystems.roots_of_session/1`, and the number of nodes from `recordings/1`, without a further query; verify with a test in its test file, and adapt its callers
- [x] 1.4 Use `system_icon` in the four places with `hero-share`, in the subsystem menu and in the dashboard's "view" links, with the number where they lead to a distributed system; give the live view's Dashboard link and the "All" tab other icons; verify that `grep -rn hero-share lib` finds nothing and that the tests of these links check the number, also with a missing node

## 2. Recorded systems

- [x] 2.1 Add `SecantService.RecordedSystems` with the grouped query, and `SecantServiceWeb.RecordedSystems` with the top-level names per group; verify with tests for changing ports, equal names on different equipment, subsystems, a blank equipment id, malformed `systems` and trashed sessions
- [x] 2.2 Add the queries for remembered systems and contributed sessions, divide these into runs and take them out of their nodes' lists; verify with tests for a hotel of three nodes, another system of a contributing node, a contributed session without spans, a node kept out, a forgotten system, one with every session in the trash and one with none left
- [x] 2.3 Work out ends, lengths and what is being recorded with `Gaps.interval/2`, and order systems and recordings by it; verify with tests for a long recording that still runs, a stale open span, a session of several spans, a run whose first node outlasts one that began later, an older session taken up again, a session without spans, a system without recordings, and natural order
- [x] 2.4 Read many sessions at once with the names that matching uses, and give the target of a session: the system, its first subsystem with a view, or none; recomputing it when a distributed system is forgotten; verify with tests for each, for two roots that share their only subsystem with a view when one is forgotten, and that the result equals that of `Systems.views/1` on the whole node
- [x] 2.5 Tell whether a distributed system has a view from the loaded definitions; verify with tests for a view of the root, of a subsystem only, of another system of the same node only, none, and for a system without runs
- [x] 2.6 Verify with a telemetry test that the number of queries for the list, for its views and for an opened row is the same for 3 and for 30 sessions, and for 1 and 3 distributed systems

## 3. The list of systems

- [x] 3.1 Add the shared switch and `SystemRecordingsLive.Index` at `/browse/systems`, with the rows, the loading, failed and empty states and "Show more"; verify with LiveView tests for each state and for the switch on both pages
- [x] 3.2 Open a row to its recordings through the address, one at a time, each leading to its target; verify with tests for a session, a run with its nodes, a run that ended in a conflict, a session without a length, "no view", a reload, a system beyond the first 50, and one that is not listed
- [x] 3.3 Grey out systems without a view and match again on a definitions load; verify with a test that loads a definition while the page is open
- [x] 3.4 Read the list again on the topics and on a timer, collecting changes while a read runs; verify with tests that the open row stays open, that a burst during one held read causes one more, and that a span and a contribution stored after their event show up with the next timed read
- [x] 3.5 Show the nodes of a distributed system and offer to forget it, with `SystemsLive.Forget`; verify with tests for forgetting, and for a system with two connected nodes

## 4. The Systems page

- [x] 4.1 Remove the off section and lead from the text to `/browse/systems`; verify with tests that an off system is not listed, one with disconnected nodes is, one in conflict is, and one whose own nodes are gone while another node claims a role is; adapt the tests of the removed section
- [x] 4.2 Update the module documentation, `guides/system-views.md` and the README for the moved section, the new page and the order of the navigation; verify that `mix docs` builds without warnings

## 5. The historical view

- [x] 5.1 Give `Nav.subsystem_menu` the function for its addresses, and show it when another system than the one on screen has a view; verify that the tests of the live view's menu pass unchanged
- [x] 5.2 Show the menu in the historical view of a session, with the time and interval on screen; verify with tests for a system, a subsystem, a tree without other views, and, with a held read, choosing after playback moved the interval past the time on screen
- [x] 5.3 Show the menu in the history of a distributed system, following the sessions of the chosen time; verify with tests for a subsystem that came later, for the system on screen not being there yet, and for a conflict
- [x] 5.4 Collapse the lanes behind a button with the number of nodes, keep them open through the address, and compute them only when open; keep the note about the plots visible; verify with tests for the first state, opening and closing, going to another run by link and by the browser's back button, scrubbing, opening during playback without setting it back, a definitions load, and a node that is off while they are collapsed
- [x] 5.5 Lead back to the row of the system in both kinds of history and in their error states, keeping the link of a session to its node's recording; verify with tests for a system, a subsystem, one shared with a part of a distributed system, such a part, a blank equipment id, a session without a view, one that is gone, and a distributed system
- [x] 5.6 Describe the menu, the lanes and the way back in `guides/system-views.md`; verify that `mix docs` builds without warnings

## 6. Integration

- [x] 6.1 Check the pages in a copy with its own port and database, filled with the descriptions and recording times of the development database: the list with a single-node and a distributed system, both histories, light and dark, by keyboard, and at 375 px without horizontal scroll; verify with screenshots
- [x] 6.2 Run `mix precommit` and fix what it reports; verify that it passes

## Workflow follow-up

- Archive `distributed-systems`, `distributed-system-records` and `distributed-system-history`, in this order, before this change: its deltas modify requirements they add.
