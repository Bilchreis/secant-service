# Tasks

## 1. Records

- [x] 1.1 Load the `ash-framework` skill. Add the domain `SecantService.DistributedSystems` with the resources for systems, their nodes and their sessions, and generate the migration with `mix ash.codegen`; verify that the migration only creates the three tables with their unique and `sec_node_id` indexes, and runs up and down in the test database.
- [x] 1.2 Actions behind the domain's functions: load everything, store a system with its nodes and new sessions in one transaction, forget a node, forget a system. Storing twice changes nothing, and storing removes nodes that no longer belong. Verify with resource tests, including that purging a session keeps the node and that forgetting a system keeps the sessions in `sec_nodes`.

## 2. Remembering

- [x] 2.1 `SecantServiceWeb.DistributedSystems` counts a system as distributed for as long as it is remembered, also with one node or none, and lists the latter without contributors or tab. Give missing nodes the time they were last there, if known. Verify with tests for the scenarios "One node left", "A conflict for a while", "System of one node" and "Node returns without its part", and adapt the existing tests that expect the old rule.
- [x] 2.2 Load the records at the start in a task, merge them with what was assembled meanwhile, and try again on failure; verify with tests for "Restart with one node off" and "Service starts before the database answers".
- [x] 2.3 Store changed systems in tasks, one at a time with the newest state, and try again after a failure; verify with tests for "Node joins during an outage" and "Node with a new description", and that a reconnect and value updates write nothing.
- [x] 2.4 Let the test cases restart the process without a store left running when the sandbox ends; verify by running the node tests ten times without a sandbox error in the output.

## 3. Address

- [x] 3.1 Add the route `/distributed/:path` with a live action of `SystemsLive.Show`, and one function that gives the address; remove the special node address from the page and `/systems/distributed`. Verify with the live view tests moved to the new address.
- [x] 3.2 Tabs, the subsystem menu, the Systems page, the dashboard, the way from a node's part and the links of view bodies use that function; verify that no link is built from the word `distributed` outside it, and with the tests for "Old bookmark", "Subsystem of the part" and "Slot cards of a hotel".
- [x] 3.3 Update the addresses in `guides/system-views.md`; verify that the guide's live view test passes.

## 4. Pages

- [x] 4.1 Load the `daisyui` skill. List remembered systems without a running node in a group of their own on the Systems page, and let their page name the missing nodes and when each last contributed; verify with tests for "Distributed system that is off" and "All nodes off", including that the view opens without a reload.
- [x] 4.2 Mark the roles of missing nodes after a restart with the node's name; verify with tests for the new scenarios of "Parts whose node has left are marked as missing".
- [x] 4.3 Forget a disconnected or missing node and a distributed system, each with a confirmation that says what is kept, on both pages. The process checks the conditions, waits for a store under way and deletes the record first. Verify with tests for every scenario of the two requirements on forgetting, a failing database, and a store that is under way.
- [x] 4.4 Describe in `guides/system-views.md` how long a system is remembered and when to forget a node or a system; verify that the text matches the pages.

## 5. Conflicts

- [x] 5.1 Find conflicts after assembling, including a role of a disconnected or missing node provided by another, and assemble a remembered system from the nodes that belong to it; put the reasons and who belongs on the list entry. Verify with tests for the scenarios of "Parts that do not fit together" and "An absent node keeps its roles".
- [x] 5.2 Refuse every write and command except `stop` in the live views of a system in conflict and of its nodes' parts, on the server, when entered and right before sending; verify with a test for each scenario of "A system in conflict is locked", and that the views of other systems are not affected.
- [x] 5.3 Load the `daisyui` skill. Show the warning in the header and the controls as locked, with forgetting the absent node offered where that ends the conflict; verify with tests for "A conflict is explained where the user works" and "Node replaced".
- [x] 5.4 Describe conflicts, their causes and what ends them in `guides/system-views.md`; verify that the text matches the pages.

## 6. Final checks

- [x] 6.1 With a server and database of its own, start the three SOTEX simulation nodes, stop one, restart the server, and verify the address, the missing node, forgetting it, and its return. Then start a second potentiostat node with the same system name and another equipment id, and verify the warning, the lock, `stop`, and that both end when it is switched off.
- [x] 6.2 Run `mix precommit` and fix what this change adds. Credo already reports findings on `main`; there must be no new ones.

## Workflow follow-up

- Archive `distributed-systems` before this change: this one modifies its spec.
- Next change: a historical view of a distributed system, built on the recorded sessions.
- Report back to RFC-110: a shared root name cannot be told from a system spread over several nodes; an id of the setup in the description would.
- `secant-systems`: the potentiostat controls and the queue editor ask `sys.writable?`; with `Widgets.writable?/2` and `runnable?/3` they would also look locked during a conflict.
- Consider splitting `SystemsLive.Show` when that change shows what the live and the historical page share.
