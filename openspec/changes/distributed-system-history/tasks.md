# Tasks

## 1. One page for both histories

- [x] 1.1 Move what `NodeBrowserLive.System` knows of a session (opening, state at a time, addresses, live link) into `SystemView.History.Session` behind the interface the design describes, with the match coming from the read task together with the values, and with the page's status apart from whether the shown time has a body; verify that the existing tests of the historical view pass without changing them.

## 2. Runs

- [x] 2.1 Read the spans of a system's sessions outside the trash in one query through the domain `SecantService.DistributedSystems` (load the `ash-framework` skill); verify with a test including a trashed and a restored session.
- [x] 2.2 `SystemView.Runs`: divide spans into runs, find the run of a time, and give its range and gaps; verify with unit tests for every scenario of "Runs" and "The run of a time", stale open spans, and one session in two runs.
- [x] 2.3 The sessions at a time, with those not recorded then, and which nodes give way; verify with unit tests for every scenario of "The sessions of the chosen time" and "Nodes that took each other's place", and a node that changed its address.

## 3. Earlier sessions

- [x] 3.1 Add the earlier sessions when the record of a system is created, in the same transaction; verify with tests for every scenario of "Earlier sessions are found", that storing it again adds none, and that a failure stores nothing and is tried again.

## 4. The historical view

- [x] 4.1 `SystemView.History.Run` with the route `/distributed/:path/history`: assemble the sessions of the time with their acquisition sources, and read the values; verify with live view tests for "Historical view of a distributed system", "Scrubbing across sessions" and "The timeline of a run", an acquisition channel whose controller is outside the system, and that a state within the same sessions takes one query.
- [x] 4.2 Mark the roles not recorded at the time in historical mode, with their own tooltip and plot badge; verify with widget tests for the two new scenarios of `system-view-widgets`, and that a session's history shows no mark.
- [x] 4.3 Say why there is no body at a time, with the timeline staying; verify with tests for both scenarios of "Times without a view".
- [x] 4.4 Plots over the run's time axis that change with the session, and the note that they end with it; verify with a test for "Crossing a restart" that only the changed node's plots are rebuilt.

## 5. Lanes and runs on the page

- [x] 5.1 Load the `daisyui` skill. Draw the lanes over the interval with session starts and links to the recordings; verify with tests for the scenarios of "One lane per node", including the number of elements in lanes and tracks when all nodes dropped out 30 000 times together.
- [x] 5.2 The list of runs, limited to the newest 50, with previous and next, all by navigating; verify with tests for every scenario of "Moving between runs", with a read held back and playback running.
- [x] 5.3 Links from the live view, the Systems page, the recording page and the historical view of a part, and back to the live view, all through functions in `SystemNav`, and update the test that expects no link; verify with tests for the scenarios of "Ways to the history".
- [x] 5.4 Describe the history of a distributed system in `guides/system-views.md`, replacing the notes that there is none and that a historical view marks no role as offline: runs, lanes, marked values, plots that end with a session, and retention; verify that the guide's test passes and the text matches the pages.

## 6. Final checks

- [x] 6.1 With a server and database of its own and node discovery off, record the three SOTEX simulation nodes, stop the potentiostat, change its description, start it again, and restart the service. Verify the run, the lanes, the view before, during and after the change, scrubbing and playing across it, the plots, and the links with all nodes off.
- [x] 6.2 Measure opening the page and a state read with 300 sessions of a system and readings of three weeks; verify that a state of 30 parameters takes under 100 ms and that no query reads the readings sequentially.
- [x] 6.3 Run `mix precommit` and fix what this change adds. Credo already reports findings on `main`; there must be no new ones, and the steps after it are run on their own.

## Workflow follow-up

- Archive `distributed-systems` and `distributed-system-records` before this change.
- Possible next changes: plots that join sessions, keeping a run as a whole, collections of systems.
- Report back to RFC-110 what the history costs a client, and that it needs to know which sessions belonged together.
