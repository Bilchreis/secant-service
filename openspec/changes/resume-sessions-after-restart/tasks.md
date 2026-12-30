# Tasks

**Needed first:** `secant_client` 0.6.0 on hex.pm with the four additions of design.md, decision 1, and the two corrections of the handshake of decision 8. They are made and tested in the `secant-client` repository. Its tests have to cover: an unchanged description, a changed one, a session that can't be read as a description, a node that is off, a restart of its `NodeSupervisor` and of `NodeTable.Owner` after a description change, a restart of the `NodeSupervisor` and of the state machine alone while a node connected by hand is off, and a start without discovery. For the handshake: an error on `describe` and a missing answer to `*IDN?` and to `describe`, each followed by a success on the same connection with the session kept; growing delays that start over with a new connection; the state and the kept error in between; and that the request is `describe` without a dot.

Tests run with `mix test`. Nothing here starts the app against the development database.

## 1. Keep what a restart would destroy

These work with the current client.

- [ ] 1.1 Keep the ids of the spans opened in the current run, in a table owned by `NodeRuntime`, and carry on only these, in both places where the tracker does so; leave a live span of another run alone when opening one is refused; verify with `RecordingTracker` tests for a span of an earlier run with a heartbeat 10 s ago, and for a refused open with a live and with a stale span of another run; open a span also when the value came in the same millisecond as the initialised connection, and verify it; adapt the test that adopts a span written directly to the database
- [ ] 1.2 Skip cycles of active sessions without running services in the finaliser's sweep, and `:pending` cycles whose recorder has not registered yet that it has read its unfinished cycles; verify with `Finaliser` tests for both, and for a session that is archived afterwards; adapt the tests that sweep a session that was never archived, and the one for registered cycles, which would otherwise pass for the wrong reason
- [ ] 1.3 Count a sync as incomplete while a node that did not answer has no services, and a node whose query was cut off as one that did not answer; verify with a `NodeManager` test in which a node answers only after the first sync and is recorded without a periodic sync
- [ ] 1.4 Ignore values in `NodeDBWriter` and statuses in both recorders once the client reports another uuid, also when that was before they started; verify with a test in which values and a BUSY status of the new description arrive while the old services still run, that the readings and cycles of the old session stay as they are
- [ ] 1.5 Keep the statuses received since the connection was initialised when `active` turns true, in both recorders; verify that statuses from before a disconnect are still forgotten, and with the status sent only before `active`, that a cycle that ended during the pause and one that ended before it without being fetched are each fetched once as a catch-up; let the incremental recorder ask when recording becomes possible in a session recorded before, and verify that an acquisition that began before the stop and ended during the pause is stored, also if the first request fails, and that one already stored is not stored again
- [ ] 1.6 Extend the restart test of the incremental recorder with 25 samples: the services start on a node that is not connected yet, and the cycle goes on at index 25 without a second cycle; hand a `:pending` cycle that is complete to the finaliser at once, and verify that it stays complete with the node off and with the next acquisition running

## 2. Continue the sessions

- [ ] 2.1 Require `secant_client ~> 0.6.0`; verify that `mix deps.get` resolves it and the whole test suite passes
- [ ] 2.2 Read the active sessions as start options for the client, with only the needed columns; verify with tests for a stored session, two with the same address, one without a stored description, and archived and trashed ones
- [ ] 2.3 Move the known nodes, `NodeSupervisor`, `NodeManager` and discovery into the group `Recording`, started and stopped by `RecordingControl` as in design.md, decision 2; verify with tests that every known node is running before the first sync and no session is archived, that the group starts once the active sessions can be read, that it comes back after it gave up, that it outlives a crash of `RecordingControl`, that no discovery starts with the client's setting off, and that the application supervisor survives all of it; adapt `NodeRuntimeTest`
- [ ] 2.4 Count a node that the client remembers but has not started again as one that did not answer; verify with a test in which a sync runs while the client brings its nodes back, that no session is archived
- [ ] 2.5 Update the module documentation of `NodeRuntime` and `NodeManager`, which says that a boot archives every session, and adapt its test; verify with a test that a known node that is off keeps its session active with running services
- [ ] 2.6 Correct the first connection step of a node so that it also fits nodes known from before
- [ ] 2.7 Show the error of a failed handshake, and that the node is asked again, in both places: the connection steps of a node without data, and the banner above the data of a known one, which says "Node disconnected" today; verify in both with tests for an error on `describe`, for no answer, and that the error is gone once the node has answered

## 3. One copy records

- [ ] 3.1 Add `RecordingLock` with its connection and the rules and times of design.md, decision 7; verify with tests with two of them on the test database and shortened times: a copy that is alone may record without a wait, only one may record, the other may after the first has ended, neither changes while the database can't be reached or does not answer, a copy goes on when its own lost connection still has the lock, and the first keeps the lock when the connections of both are ended
- [ ] 3.2 Start and stop the group by the lock, and the client's nodes with it; verify with tests that a waiting copy starts no node and archives no session, that it reads the active sessions only when it may record, that the copy that has to stop stores its buffered readings and forgets its nodes, and that a crash of `RecordingLock` does not interrupt recording
- [ ] 3.3 Let the finaliser sweep only while this copy records; verify with a test that a waiting copy leaves an unfinished cycle of an archived session alone
- [ ] 3.4 Read the records of `DistributedSystems` again before the group starts, and refuse to forget while waiting, with the reason; verify with a test that a node remembered by another copy meanwhile is kept
- [ ] 3.5 Say on the dashboard and in the pulse why a copy does not record, and refuse connecting and scanning, also when the event is sent by hand; verify with LiveView tests for the reasons, and for open pages, also the one of a recorded session, on which recording starts and stops

## 4. Stopping

- [ ] 4.1 Set `stop_grace_period: 90s` for the service in `docker-compose.yml`, with a comment on what it is for; verify with `docker compose config`
- [ ] 4.2 Describe in the README how to update and restart, with the longer timeout for the first time; describe in `guides/getting-started.md` what continues a session, what ends it, that nodes that are gone have to be closed, that one copy records per database and what a waiting one does, that a newer version must not be started next to a running one, that the lock needs a direct connection, and that a copy of the database makes the service connect to the nodes in it; correct the sentence in `guides/system-views.md` (lanes of a distributed system) that a restart of the service begins another session; verify that `mix docs` builds without warnings

## 5. The whole of it

- [ ] 5.1 Add an end to end test next to `test/e2e/node_reconnect_test.exs` that stops the group and the client's node while a simulated cryostat is recorded, starts the group again with the known nodes and the first sync, as in production, and checks that the client has a new process for the node, that there is one session, a gap, and no reading stored twice; verify that it passes with `frappy-server` available
- [ ] 5.2 Run the built image in a copy, with its own port and database and without host networking, so that discovery can't reach real nodes, and with a simulated node connected by hand that counts up; check after `docker stop -t 90`, and after `docker kill`, followed by a start, that the node is recorded into the same session with a gap in its plots; after the stop, check that every number up to the end of the recording span is stored; repeat the stop during a running export
- [ ] 5.3 In the same setup start a second container on the same database with another port; check that it waits and says so, that a restart of the database that takes 30 s leaves the recording with the first, and that the second continues the session with a gap after the first is stopped and after it is killed
- [ ] 5.4 Run `mix precommit` and fix what it reports
