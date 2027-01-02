# Proposal

## Why

To learn whether a node is connected, a page asks the node's process in `secant_client`. That process waits for the node's answers during a handshake, up to 15 s for each, and answers nobody meanwhile. So every page has a timeout and its own way to deal with silence: the dashboard and the pulse show a guess first and ask again later, the Systems pages wait up to half a second per node and read again.

## What Changes

- `secant_client` publishes the last state of each node where anyone can read it without asking the process.
- It announces a node that it connects to for the first time as connected. So far it announces the state from before, disconnected.
- The pages of the service read the published states. Their timeouts, the "silent" nodes of the dashboard and the pulse, and the asking again go away.
- A node in a handshake is shown at once as connecting, and with its name if it was described before.

Out of scope:

- What records, archives a session, closes a node or writes to one. It keeps asking the process of the node. There, silence during a handshake is a useful answer ("leave it alone"), the answer comes after everything the process has received before, and each of them waits without holding up the others since #337.
- The state machine of `secant_client`: it still waits during a handshake, and requests to the node still wait with it.
- `SystemNav.Cache` and the two trees of processes per node.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-continuity`: pages know a node's state without waiting for the node.

## Impact

- **`secant_client`**: a new function that reads the last state of a node. `NodeSupervisor.get_active_nodes/0` uses it, so it no longer hangs, and returns the states without the internals of the state machine. A minor release.
- **Code**: `Model`, `ClientNode`, the dashboard, the pulse, the Systems pages and their caches, and the fake node of the tests.
- **Database**: none.
- **Order**: first the release of `secant_client`, then the service.
