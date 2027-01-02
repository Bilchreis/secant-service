# Tasks

## 1. Published states in `secant_client` (its own repository)

- [x] 1.1 Store the state with every change that is published, announce the first connection with its new state, and add `NodeStatem.fetch_state/1`; verify with tests that it returns the state at once during the first handshake (`:connected`) and a later one (with the description), that a reader sees a change no later than its message, that it returns nothing of a process that has ended, and the new state after a crash, and that a node whose address does not answer is `:connecting` at once
- [x] 1.2 Use it in `NodeSupervisor.get_active_nodes/0`; verify with a test that it returns while a node is in a handshake
- [x] 1.3 Open a PR. After it is merged, release a minor version; the user approves the package on hex.pm

## 2. Read them in the pages of the service (after the release)

- [x] 2.1 Raise `secant_client` in `mix.exs`, and let the fake node of the tests store its state as the real one does; verify that the existing tests pass
- [x] 2.2 Read the published states in `Model.node_states/0`, and remove `silent_node/1` and the asking again from the dashboard and the pulse; verify with tests that both show a node in a handshake at once, with its name if it was described before
- [x] 2.3 Add `ClientNode.last_state/1` and use it in the Systems pages, `SystemNav.Cache`, `DistributedSystems` and the history, without timeouts, and let the pages and the two caches listen for `new_node`; verify with tests that none shows a node as connected whose process was started again. Replace the tests that delay `:get_state` for a page by ones with a node in a handshake
- [x] 2.4 Run `mix precommit` and verify that it passes
