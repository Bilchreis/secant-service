# Tasks

## 1. Client update and limit

- [x] 1.1 Run `mix deps.update secant_client` and verify `mix.lock` has 0.5.4, no other package changed, and `mix test test/secant_service/node_manager_test.exs test/secant_service/node_runtime_test.exs` passes
- [x] 1.2 Add `disconnected_at: nil` to `NodeFixtures.node_state/3` and a helper `disconnect_node(node_id, at)` that updates the fake state machine and broadcasts the `state_change`; add `:disconnected_at` to `Model.node_summary/1`; verify with a test that the summary of a disconnected fake node has the time
- [x] 1.3 Remove `check_node_capacity/0`, its error branch and `max_connected_nodes` from `DashboardLive.Index`; verify `grep -rn "max_connected_nodes\|limit_reached" lib config test` finds nothing and the existing connect tests pass

## 2. Grouping

- [x] 2.1 Create `SecantService.NodeGroups` (`group/2`, `sort_members/1`, `primary/2`, `key/1`) as in design decision 1; verify with unit tests for: nodes without an equipment id apart, online before offline, port 9999 before 10802, offline by time with `nil` last, ties by address, the node on screen primary only while online, the last disconnected primary with none online, `shown` for a stale node on screen, and `online_count`
- [x] 2.2 Change `Model.get_default_node_id/1` to an online node with services, then the one with services that disconnected last, then any; verify with tests for each of the three and for one online node among several stale ones

## 3. Dashboard node list

- [x] 3.1 Load the `daisyui` skill, then add `SecantServiceWeb.NodeGroupComponents.member_list/1` (headings, address, state dot and label, `<.local_time>`, "never connected", "not answering", mark for the node on screen, slots for the link and the close action); verify with component tests for each label and the order
- [x] 3.2 Rework `NodeTabs.node_tabs/1` to one split button per group with the ids of design decision 3, the number of nodes on the dropdown button and the "N online" hint; verify in `dashboard_live_test.exs` that 3 nodes of one equipment id give one button, that it opens the online node from another group and from a stale one, that a dropdown entry opens its node, that a single node has no dropdown, and that a node getting an equipment id joins its group
- [x] 3.3 Replace `hidden_node_ids` by `hidden_groups` and list groups in the hidden menu; verify with tests that hiding covers a node that joins later, that showing brings the group back, that hidden groups survive switching nodes, and that an unknown key in the event changes nothing
- [x] 3.4 Verify with a LiveView test that a node of the same group coming online leaves the stale node on screen and shows "1 online"

## 4. Closing in NodeManager

- [x] 4.1 Let `FakeNodeStatem` also register in `SecantClient.Registry.NodeServices`, so the real `SecantClient.NodeServices.stop/1` stops it; verify the existing node tests still pass
- [x] 4.2 Add `NodeManager.close_nodes/1` as in design decision 4 and `{:node_closed, node_id}` from every retirement; document both in the moduledocs of `NodeManager` and `Topics`; verify in `node_manager_test.exs`: a disconnected node is stopped, its session archived and `node_closed` broadcast; one in `:could_not_initialize` is closed; an online, a paused and an unanswering node are kept and reported; a node without services gets `node_closed`; closing twice reports it closed both times; a full sync that finds a node gone sends `node_closed`; a crash of the services does not
- [x] 4.3 Verify with a test that a node started again before `NodeManager` handles `client_stopped` keeps its new session, has the old one archived and sends no `node_closed`
- [x] 4.4 Verify with tests that readings buffered before the close are stored, that the last recording span is closed, and that another node's services keep their pids while 20 nodes are closed
- [x] 4.5 Verify with a test that closing one node that does not answer within the timeout delays neither the closing of others nor a `new_node` handled meanwhile

## 5. Closing on the dashboard

- [x] 5.1 Add the confirmation dialog with `close_request`, its text from `:data_retention_days`, and the buttons of design decision 6; verify with tests that each of the four places opens it with the right nodes, that cancelling closes nothing, that the numbers per equipment id and of hidden nodes are right, and that no button shows when nothing can be closed
- [x] 5.2 On confirm, call `NodeManager.close_nodes/1` and show how many were closed and which were kept; verify with tests that a node that reconnected while the dialog was open is kept and named, and that one that disconnected after it opened is not closed
- [x] 5.3 Handle `node_closed`: drop the node, switch when it was on screen, clear the page when it was the last; verify with two LiveViews that both drop the node, that the one showing it switches to its group's online node with a flash, and that closing the last node shows the connect form

## 6. System tabs

- [x] 6.1 Give `SystemNav` entries `online?` and `disconnected_at`, replace `put_connected/2` by `put_connection/2`, and adapt `SystemNav.Cache` and `SystemsLive.Show`; verify `system_nav_test.exs` and `system_nav_cache_test.exs` pass with added cases for the time after a disconnect and `nil` after a reconnect
- [x] 6.2 Add `SystemNav.tabs/2` with grouping, the new order and `current`; verify with unit tests for: one tab for several nodes, the same local name on two equipment ids, nodes without an equipment id apart, ties by equipment id then natural local name, the order unchanged when a node moves to another port, and a subsystem on screen
- [x] 6.3 Rework `system_tabs/1` with the dropdown and the "N online" hint; verify in `system_view_nav_live_test.exs` that the tab opens the connected node from a stale one, that a dropdown entry opens the tab's system on that node, that a node of the group connecting leaves the view on screen, and that closing another node removes it from the dropdown
- [x] 6.4 Update the "Navigation" part of the `SystemsLive.Show` moduledoc and the moduledocs of `SystemNav` and its components; verify they match the behaviour of 6.1 to 6.3

## 7. Systems page

- [x] 7.1 Track connection states in `SystemsLive.Index` and show one section per equipment id with the node's address, state and dropdown; verify in `systems_index_live_test.exs` that several nodes give one section showing the online node, that nodes without an equipment id have their own, and that a disconnect moves the section to another online node
- [x] 7.2 Keep the chosen node and the expanded systems per group; verify with tests that a chosen node stays when another connects, that its links lead to it, that closing it falls back to the default, and that expanded systems stay expanded after switching
- [x] 7.3 Update the moduledoc of `SystemsLive.Index`; verify it describes sections, choice and expansion as built

## 8. Integration

- [x] 8.1 Adapt `test/e2e/node_reconnect_test.exs` if needed and add a case against the real client: a server that goes away gives a disconnect time, closing it stops the connection attempts, and starting it again and connecting gives a new session; verify the e2e test passes
- [ ] 8.2 Check the running dev server (user-managed; do not start it) with the `run-app` skill: the grouped list with a long dropdown, the dialog, the system tabs and the Systems page, in light and dark, by keyboard, and at 375 px without horizontal scroll; close nodes there only after asking the user; verify with screenshots
- [x] 8.3 Run `mix precommit` and fix anything it reports; verify it exits 0

## Workflow follow-up

- Archive this change after review.
