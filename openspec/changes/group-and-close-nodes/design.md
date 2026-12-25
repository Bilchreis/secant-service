# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- **`secant_client` keeps a node until it is told to stop it.** `SecantClient.NodeServices.stop/1` stops the node's processes and forgets its start options, so neither its reconnects nor a restart of the client bring it back. It takes a few hundred milliseconds at most per process that has to be killed.
- **Nothing in this app calls it.** `NodeManager` notices a missing client node only at its next full sync, up to 10 minutes later, and then stops the services and archives the session.
- **`{:node_services_stopped, node_id}` does not mean the node is gone.** It is also sent when crashed services are about to be restarted, and the dashboard ignores it on purpose.
- **The dashboard's list** (`active_nodes`, `%{node_id => summary}`) is filled by `Model.get_initial_model/0` and by `state_change`, `new_node` and `description_change` messages. No message removes an entry.
- **The system tabs** come from `SystemNav.Cache`, one ETS row per node with running services, whose entries carry `connected?`. The page's own node is kept apart (`nav_own`).
- **A discovered node** that comes back at its old address while still listed keeps its session when its description is unchanged. A closed one starts a new session, because the client's identity of the node goes with its processes.

`secant_client` 0.5.4 adds `disconnected_at` to the node state: set when the connection is lost, kept while reconnects fail, cleared once the node is initialized again, `nil` for a node that was never connected.

## Goals / Non-Goals

**Goals:**
- One implementation of grouping, order and primary node for the dashboard, the system tabs and the Systems page.
- `NodeManager` stays the only place that ends a session.
- Closing many nodes blocks neither `NodeManager` nor a page.

**Non-Goals:**
- Changing how nodes are discovered, reconnected or recorded.
- Storing groups, hidden groups or disconnect times. They live as long as the page or the client's node process.

## Decisions

### 1. A pure module does the grouping: `SecantService.NodeGroups`

It lives in the core, since `SecantService.Model` uses its order to pick the default node. `group(members, current_address)` takes maps with `:address`, `:equipment_id`, `:online?` and `:disconnected_at` and returns the groups with `key`, `members` (sorted), `primary`, `shown` and `online_count`. `sort_members/1` and `primary/2` are public, so the tabs and the Systems page apply them to their own keys.

- **Key:** `{:equipment, equipment_id}`, or `{:node, address}` without one. The tabs add the local name.
- **Online:** client state `:initialized`, whether or not `active`. For system entries it also needs the session's uuid, as `connected?` does today.
- **Order:** online first by `{host, port}` with the port as an integer, then offline by `disconnected_at` descending, `nil` last, ties by address.
- **Primary:** the node on screen if online, else the first member in that order.
- **Shown:** the node on screen if it is a member, else the primary.

*Alternative:* group in each component. Rejected: three copies of the same order and primary rules would drift apart.

### 2. The dashboard keeps its flat node map

`active_nodes` stays as it is and the groups are derived when `node_tabs` renders. Every existing handler keeps working, and a node that changes its equipment id moves to its new group without extra code. `Model.node_summary/1` additionally keeps `:disconnected_at`.

Deriving 100 nodes' groups is a sort of 100 maps. It runs when `active_nodes`, the hidden groups or the node on screen change, not on value updates. Failing reconnects publish nothing, so stale nodes cause no renders.

`hidden_node_ids` becomes `hidden_groups`, a set of group keys. The events carry the key's hex form, which is also its DOM id, and it is only compared with those of the current groups, so nothing from the client is turned into a term.

`Model.get_default_node_id/1` picks an online node with running services, then the one with services that disconnected last, then any node.

### 3. Markup: a split button and a daisyUI dropdown

A group is a wrapper with a stable id, `node-group-<hex of the key>`, holding the main button and, with more than one member, a second button that opens the dropdown. Main button and entries send the existing `node-select` with the address of the rendered primary or member. If the primary changes between render and click, the user opens the node the button's tooltip named.

- The existing id `node-tab-<address>` stays on the main button and names the node it shows. Dropdown entries get `node-entry-<address>`. The system tabs do the same with `system-tab-…` and `system-node-…`.
- The dropdown uses the same focus-based daisyUI `dropdown` as the hidden-nodes and subsystem menus, scrolls at `max-h-[60vh]`, and has "Online" and "Disconnected" headings.
- Times use `<.local_time>`, each with its own id.
- A node in `:could_not_initialize` has no useful disconnect time while its connection is open; its entry reads "not answering".

The system tabs keep `<.link navigate>` for the main part and use links in the dropdown. The entry and heading markup is one shared component, `SecantServiceWeb.NodeGroupComponents.member_list/1`, with slots for the link or button and the close action.

**Size:** an entry is about 500 bytes of HTML, so 100 nodes add about 50 kB to the first render, sent once. Later renders send only the changed dynamic parts.

### 4. Closing goes through `NodeManager`, the waiting happens in a task

`NodeManager.close_nodes(node_ids)` returns `:ok` at once and reports to the caller with `{:nodes_closed, %{closed: ids, kept: ids}}`.

```
Dashboard        NodeManager            Task                    secant_client
   | close_nodes ---->|                    |                          |
   |<------ :ok ------| start_child ------>|  per node, 10 at a time: |
   |                  |                    |-- get_state ------------>|
   |                  |                    |   closable? else :kept   |
   |                  |                    |-- NodeServices.stop ---->|
   |                  |<- client_stopped --|                          |
   |                  |   stop services, archive                      |
   |<- node_closed ---|   (broadcast to every page)                   |
   |<- nodes_closed --|                    |                          |
```

- **Check:** a node is closable in state `:disconnected` or `:could_not_initialize`. The task asks the state machine just before stopping it, with the existing `:node_state_timeout`. No answer means a handshake is under way, so the node is kept.
- **Client first, then services.** The other order would let `NodeManager` restart the services, because the client still had the node.
- **On `client_stopped`,** `NodeManager` looks the node up in the client's registry once more. If discovery has already started it again, it ends the old session at once (the new one may never send a description), syncs the node, and sends no `node_closed`. Otherwise it retires the services as the full sync does.
- **Two users closing the same node:** the second task finds no state machine and counts the node as closed. Retiring services that do not run is a no-op.
- **`NodeServices.stop/1` can exit** if the supervisor ends at the same time. The task catches that and treats the node as closed when its registry entry is gone.

*Alternatives:*
- *Calling the client from the LiveView and then `sync_nodes/0`.* Rejected: a full sync asks every state machine for its state, and nothing would tell other pages that the node is gone.
- *Closing inside `NodeManager`'s own process.* Rejected: a state machine in a handshake can take seconds to answer, and 95 of them in turn would hold up starting services for new nodes.

### 5. A new message says that a node is gone

`{:node_closed, node_id}` on `Topics.node_services/0`, after `{:node_services_stopped, node_id}`. `NodeManager` sends it whenever it retires a node the client no longer has, so the full sync's cleanup reaches the dashboards too. A closed node that never had services gets only `node_closed`.

- **Dashboard:** drops the node from `active_nodes`. If it was on screen, it patches to the primary of its group, or the default node, with a flash. It waits until no node was closed for 200 ms before it does: when a whole group is closed, it would otherwise step through all of its nodes and load each. With no node left it clears `current_node`, so the empty page shows.
- **Systems page:** drops the node.
- **`SystemNav.Cache`:** needs nothing new. It already drops the row on `node_services_stopped`.
- **System view of the closed node:** stays on screen with its last values and its own tab, as today when its services stop.

A `state_change` that was on its way could put a closed node back into the list. The state machine is dead before `node_closed` is sent, and local delivery keeps that order, so this is not handled further.

### 6. One confirmation dialog, on the server

The existing `<.modal>`, driven by an assign `close_request` that holds the node ids and where they came from. The ids are fixed when the dialog opens. The dialog lists the numbers per equipment id, and how many of them are in hidden groups. Each equipment id is a `<details>` listing its nodes' addresses and disconnect times, as they were when the dialog opened, each with a button that closes that node at once. The dialog is the confirmation, so it asks no second time. A node leaves the dialog when it is closed, by anyone, or found to be connected again. The retention days come from `:data_retention_days`, as in the data browser.

A `data-confirm` like the pause button's was the alternative. It cannot list what would be closed, and the user asked for a dialog.

The buttons that open it: per closable entry and "Close N disconnected" in the dropdown, "Close all disconnected" beside the hidden-nodes button, and one in the stale banner and the `node_unavailable` panel for the node on screen, which covers nodes without a dropdown.

### 7. System entries carry the disconnect time

`SystemNav.node_entries/4` takes the connection as `%{online?:, disconnected_at:, state:}` and keeps all three in each entry. The client state is needed for the labels "not answering" and "never connected". `put_connected/2` becomes `put_connection/2`. `SystemNav.Cache` and `SystemsLive.Show` get them from the client state they already read, so there are no extra calls. `SystemNav.tabs/2` groups the entries by equipment id and local name and orders the tabs. The cache's rows and its `system_nav_updated` message keep their shape.

### 8. The Systems page learns connection states

It subscribes to `state_change` and reads the initial states with `Model.get_initial_model/0`, which asks all nodes at once with a 500 ms timeout. A node that does not answer counts as offline without a time until its next state change. When a node's services become ready, its state is read again. A node without systems gets no entry in its section. Chosen nodes are kept per group key and dropped with their node. A session's record requires an equipment id, so sections and tabs of nodes without one do not occur live; the grouping handles them and is unit-tested. The expanded systems are kept by group key and local name instead of address, so they survive switching the node.

### 9. The connection limit goes away entirely

`check_node_capacity/0`, its error text and the `max_connected_nodes` lookup are removed. The setting is documented nowhere. The dashboard has no login, so the limit was the only bound on connections opened by hand. Discovery never respected it, and a hand-made connection that fails is stopped by the client at once.

### Database

No migration, and no change to hypertable data. Closing runs the existing `:archive` action once per node with a session: one read and one update each, plus the existing storage recalculation job. 95 nodes mean about 190 small queries, one after the other in `NodeManager`. No plot or reading query changes.

## Risks / Trade-offs

- [A node reconnects between the check and the stop, and is closed while online] → The window is one local call. Discovery finds the node again within a minute, as a new recording. A node connected by hand has to be connected again.
- [A closed node comes back as a new recording, where one left alone would have continued its old one] → The dialog says so.
- [Closing starts the retention period for recordings that would otherwise have stayed active] → The dialog names the period and the favourites exception. The recording can still be marked as a favourite afterwards.
- [Two devices share an equipment id by mistake, and one is less visible] → The button says how many nodes are online when the shown one is not, the dropdown shows the number of nodes, and both online nodes are at its top.
- [Anyone who can open the dashboard can close nodes for everyone] → Only nodes that are not connected can be closed. Access control is out of scope.
- [Archiving many sessions queues as many storage jobs] → That Oban queue already runs two at a time.

## Migration Plan

Deploy as usual; no data changes. Rolling back restores the old list, and nodes closed in the meantime stay archived.
