# Design

## Context

See proposal.md for the motivation.

- `SecantClient.NodeStatem` is a `gen_statem`, registered by node id in `SecantClient.Registry.NodeStatem`. During a handshake it waits in a `receive` inside a callback. `:get_state` returns its whole state, with the parsed description.
- It publishes its changes as messages (`publish_statechange/2`, `publish_new_node/2`, `publish_descriptive_data_change/2`, `publish_secop_conn_state/2`). Two of them don't tell the new state: the first connection is announced with the state from before, and `conn_state` before the state is changed.
- Each node has an ETS table, `SecantClient.NodeTable`. Its owner starts before the state machine, outlives a crash of it, and ends with the node.
- Readers in pages: `Model.node_states/0` (0.5 s, returns the silent nodes too) and `NodeControl.client_state/2` (0.2 to 2 s).

## Goals / Non-Goals

**Goals:**

- A page never waits for a node, and doesn't get the state of a process that has ended.

**Non-Goals:**

- One way to read states for everything. What records and archives keeps its own, see proposal.md.
- Publishing requests in flight, or other internals of the state machine.

## Decisions

### The state goes into the node's own table

The state machine writes `{self(), state}` under `:statem_state` into the node's `NodeTable` with each change that it publishes, before the message is sent. So who reads after a message sees at least that change. The four functions that publish get the new state and do both. The one message without a state, that a connection by hand has failed, stays as it is. What belongs only to the state machine (`pending`, `unsure`, `last_seen_update_ts`, `handshake_delay`, `handshake_failure`) is left out. If the table is gone for a moment, its owner is being restarted and the process with it, so the write is skipped.

The first attempt to connect takes up to 3 s if the address does not answer. So a state is also stored at the start of the process, as `:connecting`, except for a node that is connected by hand: it is given up if that fails, and so far is listed only once it is connected.

For this, the first connection is announced with the new state, `:connected`. Otherwise a node would be listed as disconnected during its whole first handshake, and could be closed from the dashboard as such.

*Alternatives:*

- The value of its entry in the registry. It disappears with the process, but every message sent to the node through the registry copies it, with the description.
- A table of its own for all nodes. It needs an owner and somebody to clean up; the node's table has both.
- A handshake that does not block, as states of its own in the state machine. This removes the cause, and the process could always answer. But it rewrites how nodes are connected, the part where a fault stops recording, for the sake of pages.

### A read checks the process

`NodeStatem.fetch_state(node_id)` returns `{:ok, state}` only if the stored state was written by the process that is registered for the node now and is alive, else `:error`. So the state of a crashed process is never returned. The table is looked up with `NodeTable.fetch_table/1`, which does not log an error for a node without one.

`NodeSupervisor.get_active_nodes/0` uses it.

### The pages

`Model.node_states/0` returns the nodes of `get_active_nodes/0`, and no silent ones. The Systems pages and their caches read one node with `ClientNode.last_state/1`. Removed are `Model.silent_node/1`, the asking again of the dashboard and the pulse, the timeouts, and the second read of `DistributedSystems` after a silent client. `NodeControl.client_state/2` stays for the check before a write to a node.

`SystemNav.Cache` and `DistributedSystems` keep what they have read and listen for changes. They do not hear of `new_node`, which is all that a restarted process announces before its handshake ends, so they listen for it too.

An open page, or one of these caches, is not told that the process of a node has crashed. It keeps the last state until the new process announces one, as now.

## Risks / Trade-offs

- [Two sources of truth in `secant_client`] → all writes go through the functions that publish, so a change can't be announced without being stored. What decides about recording does not use the copy.
- [Each write copies the description into ETS] → only on a change of state, and a read copies as much as the answer of `:get_state` does now.
- [A page shows a node in a handshake by its last state, `:could_not_initialize`, also while it is tried again] → as the dashboard does now after such a state was announced.

## Migration Plan

`secant_client` gets a minor version. The service then raises its requirement in `mix.exs`. Going back is a revert of that.
