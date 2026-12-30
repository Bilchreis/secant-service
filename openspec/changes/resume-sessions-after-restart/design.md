# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- **A session is the client's uuid.** `SecantClient.NodeStatem` draws a random uuid when it starts and a new one when the description changes. `NodeManager`, `RecordingTracker` and the acquisition recorders all compare it with the uuid of their session.
- **The client can already continue a session.** After a crash of the state machine it takes the uuid and the description from the node's ETS table, and keeps the uuid if the next description is the same (`restore_identity/1`). The table is empty after a restart of the service.
- **What works below the session continues by itself.** `NodeDBWriter` loads the last stored readings and skips repeats. The acquisition recorders pick up the unfinished cycles of their uuid. They only never see that uuid again.
- **`NodeManager` archives every active record the client does not know.** On boot that is all of them.
- **The whole description is stored** as JSON text (`sec_nodes.describe_message_raw`).
- **Nothing keeps a second copy of the service off a database.** It connects to the same nodes and archives the sessions it does not know. Recording starts before the web server, so even a copy that then fails because its port is taken can do this.
- **The pages need the client's processes.** They read the client's registry and subscribe to its PubSub without a guard. They fail if these are not there, and an open page ends with them.
- **The first sync would come too early.** The client starts remembered nodes in a separate task, while `NodeManager` syncs as soon as it starts and archives every session whose node it does not find. Archiving also finalises the session's running acquisition.

This was read from the code of the service, of `secant_client` 0.5.4 and of Postgrex 0.23.1. The times are configured limits, not measurements.

## Goals / Non-Goals

**Goals:**
- One path for a restart of the service, a kill, and a restart of `NodeRuntime` alone.
- Use the client's existing way to continue a session, not a second one in the service.
- Never hide a pause.
- A second copy of the service that is started on a database does no harm. The lock is no strict guarantee: writes do not check it (decision 7).

**Non-Goals:**
- Making the pause as short as possible. Migrations before the start are part of it, and belong to the change about updates.
- Two versions recording at once, or a change of versions without a pause. A second copy only waits.

## Decisions

### 1. The client is given the sessions to continue

`secant_client` 0.6 gets four small additions for this. Existing users of the library see no difference. It also gets two corrections of the handshake (decision 8).

1. **A session in the start options of a node:** `session: %{uuid: uuid, raw_description: description}`, as JSON text or decoded. `NodeTable.Owner` parses it like a description received from the node, and puts the description and the identity into the table before the state machine starts. `restore_identity/1` does the rest. If it can't be read as a description, that is logged and the node starts without a session.
2. **The remembered session follows the node.** When the uuid changes, the client stores the new session in the options it remembers for that node, unless the node was forgotten meanwhile. `NodeTable.Owner` takes the session from there, not from its own start options, so the options are stored before the node is started. Once a node has an identity it counts as `manual: false`, both when it is started again from the remembered options and when only its state machine restarts: a node connected by hand would otherwise be given up if it is off while the client restarts it. Otherwise a restart inside the client would bring back a session that has ended. As a side effect such a restart no longer splits recordings, which it does today.
3. **The remembered addresses can be read** (`NodeSupervisor.remembered/0`). After a restart inside the client its nodes come back one after the other in a task, and the service has to tell such a node from one that is gone (decision 3).
4. **`discover: false` in the options of `SecantClient.Supervisor`,** as the service starts discovery itself (decision 2).

*Alternatives:*
- **The service maps the client's uuid to its own.** Every process that compares uuids would have to know the mapping, and the comparison of descriptions would exist twice.
- **Passing a hash of the description.** The client hashes the parsed term with `term_to_binary`. A new version of the parser or of OTP can change that hash, which would split the recordings at exactly the updates this is for. Parsing the stored JSON with the running version avoids it, and needs no new column.
- **A uuid derived from address and description.** Two sessions with the same description, one of them closed by hand, could not be told apart.
- **Giving the client a list of nodes to start with.** It starts them in a task, so `NodeManager` could sync before they are there. The service can start them itself with `NodeSupervisor.start_child/1`.

### 2. The service starts recording as one group, known nodes first

Everything that makes the service record is moved into one supervisor, `Recording`. Its children start in this order:

1. The nodes of the active sessions, each with its session. This is done when the next child starts: starting a node does not wait for its connection. One that is running already is left alone. If one can't be started, the start of the group fails and is tried again, as the first sync would archive its session.
2. `SecantService.NodeSupervisor` and `NodeManager`, whose first sync now finds every known node.
3. The client's `NodeDiscover`, with the callback the client uses itself. A known node that answers a scan is running by then. The existing setting `config :secant_client, start_node_discover: false` still turns discovery off, for tests and for copies that must not reach real devices.

The client without nodes and the registries stay in `NodeRuntime` and always run. So the pages work whether this copy records or not, and stay open when that changes.

`RecordingControl`, the last child of `NodeRuntime`, starts and stops the group. The group runs as a temporary child of a `DynamicSupervisor` before it, with no time limit for its stop. So it outlives a crash of `RecordingControl`, and its writers keep their time to store.

Every 2 s, and when the lock reports a change, `RecordingControl` compares what should run with what runs. It starts the group when this copy may record (decision 7) and the active sessions could be read. When this copy may not record, neither the group nor any client node may run: it stops the group, then every node with `NodeServices.stop/1`, so that the client forgets it, and sends the two messages that `NodeManager` sends when a node is closed (`:node_services_stopped` and `:node_closed`), which the pages and caches follow. The page of a recorded session does not handle the second one and crashes on it, already today.

If the group gives up, the next comparison starts it again. So a database that is away never stops the application, and nothing waits inside the start of a supervisor. `RecordingControl` never calls the application supervisor, so it can't block a stop.

**The known nodes** come from the `:active` records: uuid, host, port, `inserted_at` and `describe_message_raw`, nothing else.
- Two active records with the same address: the newest is continued. `NodeManager` archives the other at its first sync.
- No stored JSON (the column is nullable): the node is connected without a session and gets a new one.
- Nodes start with `manual: false`. With `manual: true` the client gives up when the first attempt fails. The dashboard's first connection step says that such a node "answered a discovery scan"; the text has to cover nodes known from before.

**If they can't be read**, recording does not start, and the next comparison tries again. Starting without sessions would archive all of them and lose the nodes connected by hand, for good.

In tests the group has only `NodeSupervisor`, as today.

### 3. Sessions are kept because the node is described from the start

With the description in the table, the client reports a node as described while it is still connecting. For `NodeManager` this is the state of a node that disconnected: it starts the services under the old uuid and keeps the record active. No grace period or list of awaited nodes is needed, and closing such a node on the dashboard works as for any disconnected one.

One case is missing today. A node whose state machine does not answer within 5 s is left alone by the sync, and the next one is 10 minutes later. When its description is unchanged, the client reports no new node or description that would trigger one before. So a sync counts as incomplete while a node that did not answer has no services, and is retried with the existing backoff. A node whose query was cut off counts as one that did not answer, which today gets lost. So does a node the client remembers but has not started again yet. Today a sync in that moment archives its session.

A node can also stay in that state: when its processes crash more than 3 times in 5 s, for example over something the node sends, the client gives it up but still remembers it. Its session would stay active without being recorded, and the node would not be on the dashboard to be closed. `NodeManager` therefore starts such a node again, first after 2 s, then with pauses that double up to a minute, and start over once the node ran for a minute. This is how it treats its own services. The client continues the session it remembers, so there is only a gap. If the client brings the node back by itself, the request changes nothing.

*Alternative:* archive the session after a time limit. That ends the recording in the middle of an experiment, and a node connected by hand would stay gone.

Services that run before the node answers bring two cases that hardly occur today:

- **The description has changed.** The client reports the new uuid and activates the node at once, while the old services still run. The writer and the recorders take values and statuses by address, and would store readings and cycles in the old session. They therefore ignore both once the client reports another uuid, and check it once when they start.
- **The status comes before `active`.** Activating a node first sends all values and then the answer. After a restart `active` starts as false, so the recorders see recording become possible only after the statuses, and then forget them, as those could be from before a disconnect. A controller that is idle would not report again, and its cycle would stay unfetched. Statuses received since the connection was initialised are therefore kept.

The incremental recorder needs one thing more. Today it asks for data while it knows no status, and so finds an acquisition that began just before the stop and ended during the pause. With the status kept it would see an idle controller and not ask. It therefore asks when recording becomes possible, in every session that was recorded before, with the retries it has for short acquisitions today. It recognises an acquisition it already has by its id.

The tracker already accepts a value that came before `active`, if it came after the connection was initialised. It compares the two times in milliseconds, and takes equal ones for "not after". A fast node that then stays quiet would not open a span. It should go by the order of the messages.

### 4. A span is only carried on within one run

`RecordingTracker` carries on a span that was alive within the last 45 s. This is for a crash of the tracker, during which values kept being stored. After a kill and a quick restart of the service the same rule would hide the pause.

The tracker therefore only carries on a span that was opened in the current run of the recording group. The ids of these spans are kept in a table that `NodeRuntime` owns and that is emptied when the group starts. Any other open span is closed at its heartbeat as `:interrupted`. This needs no comparison of clocks, which would fail between two hosts.

The tracker has a second place where it carries on a span: when opening one is refused because another is open. The same rule applies there. If that span is not of this run and still alive, another copy has opened it since: the tracker writes nothing and tries again at its next heartbeat. Closing it would leave a gap over everything the other copy records.

A clean stop closes spans as `:stopped`, as today. The plots then show "Recording stopped", after a kill "Recording interrupted".

*Alternative:* a lower limit than 45 s. No limit tells a restart of 5 s from a crash of the tracker.

### 5. The sweep leaves active sessions alone

The finaliser sweeps 5 s after the start. It takes every cycle with chunks whose session has no running services. A session that is about to continue looks like that if its services take longer to start, and its running cycle would be finalised as incomplete.

`cycles_needing_finalisation/1` therefore also returns the state of the session. A cycle of an `:active` session without running services is skipped. Nothing is left behind: either the services start and the recorder picks the cycle up, or `NodeManager` archives the session, which sweeps it.

A second rule sweeps a `:pending` cycle after 30 s even if its services run, unless a recorder has registered it. A recorder does so only after it has read its unfinished cycles, which can take a while when the database is slow. Recorders therefore also register that they have done this, and the rule applies only to controllers whose recorder has.

A `:pending` cycle that is marked complete has all its samples and only waits to be joined. The recorder hands it to the finaliser at once. Today it would take it up again, wait for the node, and mark it incomplete if the next acquisition is already running.

### 6. Time for a clean stop

The supervisors stop in reverse order of their start: the web server first, then the nodes in parallel, the database connection last. The limits add up like this:

| | Limit |
|---|---|
| Web server, waiting for open requests such as an export | 15 s |
| Acquisition recorder, per controller | 8 s |
| Recording tracker | 8 s |
| Database writer | 30 s |
| Plot cache and node values | 10 s |

That is about 70 s with one controller, and 8 s more for each further controller of a node. It is reached only with a slow or unreachable database. Normally a stop takes as long as the last write. `stop_grace_period: 90s` covers it. Nodes are recorded while the web server waits, so an export delays the stop but does not lengthen the pause.

*Alternative:* stopping the nodes before the web server. The pause would then include the wait for open requests.

### 7. One copy records: a lock in the database

A new process, `RecordingLock`, asks every 2 s for a Postgres advisory lock (`pg_try_advisory_lock`) with a fixed key. It uses a connection of its own: a Postgrex pool of one with the settings of the `Repo`, a limit of 5 s for connecting and for an answer, and at most 2 s between attempts to connect. Asking again on the connection that has the lock succeeds. So one query takes the lock, checks it, and takes it back after a lost connection.

Postgres keeps the lock until the connection ends, separately for each database. Nothing is left to clean up after a kill, and labs with a database each on one server don't get in each other's way. The connection sets `idle_session_timeout` to 15 s, so Postgres also ends it when the host of the copy is gone, cut off or frozen. That counts only between questions, so the question is prepared once for each connection and is a single message from then on.

| | The copy records | The copy waits |
|---|---|---|
| **It gets the lock** | goes on | starts recording; if it has seen another copy with the lock, after 25 s |
| **Its own lost connection has it** | goes on | |
| **Another copy has it** | stops | waits |
| **No answer** | goes on, as today when the database is away | waits |

- **Its own lost connection:** after a network failure the lock can still be held by the connection that was lost, until Postgres ends it after 15 s. Each copy has a random id in the name of its connection (`application_name`), which outlives a crash of `RecordingLock`. A copy that does not get the lock looks up the name of the connection that has it. So a copy that is alone never stops because of itself.
- **Stopping at once:** another copy does not give the lock back, and as soon as it records, going on would store readings twice. If only the connection of the lock was lost for a moment and a waiting copy was faster, this costs a gap of about 25 s. That is accepted, as it keeps the rule simple.
- **Why 25 s:** by then the previous copy has asked, got its answer and stopped, also with a slow database.
- **A copy asks at once on its first connection after its start.** If that fails, or once it has seen another copy with the lock, it is a waiting copy.
- **A waiting copy asks only after 10 s on the same connection.** After a restart of the database, the copy that was recording comes first. Postgrex reconnects by itself and quickly, so the query itself has to compare `pg_backend_pid` before it takes the lock. Waiting for an answer to fail would not notice every restart.

A copy whose first query gets the lock starts at once. That is the normal case. A waiting copy starts about 27 s after the other one was stopped or killed, and about 42 s after its host was lost.

`RecordingLock` alone decides whether this copy may record, and keeps the answer and the reason where everybody can read them without asking the process, which may be waiting for the database. It reports changes over PubSub. It also keeps whether the last answer was that this copy has the lock. Only then are sessions started, reactivated or archived, chunks swept, and spans of another run closed: a copy that was cut off may find the work of the one that took over. After a crash of its own it goes on from its last answer: a copy that recorded still counts as recording, and may find the lock held by its own closing connection for a moment.

**What a waiting copy does.** It serves its pages with the stored data. The dashboard, and the pulse on every page, say that another copy is recording, that the database can't be reached, or that recording is about to start. Connecting a node, scanning, and forgetting nodes of a distributed system are refused, as it would take every node for disconnected. Connecting and scanning are also refused until the known nodes have been started, as a known node connected by hand before that would lose its session. The finaliser does not sweep: it could join chunks that the other copy is deleting. Jobs already handed to it go on, as they only join stored data. Oban's jobs run in both copies, as Oban is made for that.

**Before recording starts,** `DistributedSystems` reads its records again. It reads them only once today, and would write back what the other copy has changed since. When the service starts, that process is not there yet and reads them by itself.

**Position:** `RecordingLock` starts after the `Repo` and the PubSub, and before everything that stores. On a stop the lock is released only when everything is stored.

In tests the lock is off and counts as held. Tests of the lock use their own keys.

*Alternatives:*
- **Recognising the own lost connection** by its process id in Postgres. It fails when an answer is lost or an id is used again.
- **Only a time limit, without a name,** longer than the own connection can last. A copy that was cut off would go on until then next to the one that took over.
- **`Postgrex.SimpleConnection`,** which reports a lost connection at once. Its queries have no time limit, so an answer that never comes would block it for good.
- **Checking the lock with every write.** This would make it a strict guarantee, at the cost of every write path. Two copies on one database are a mistake or a short moment during an update, not normal operation.
- **A row with a heartbeat.** It needs a time after which the row counts as abandoned. After every kill the service would wait for that long.
- **Refusing to start without the lock.** Simpler, but Docker would restart the second copy for ever, and only its log would say why. Nor could it take over.
- **A lock per lab in a shared database.** Sessions, the sweep, jobs and pages would all have to know the lab. One database per lab needs none of this.

### 8. A failed handshake is repeated

After a restart of the whole host, the nodes on it may still be starting when the service connects. If a node accepts the connection but answers `describe` with an error, the client goes to `:could_not_initialize` and asks again only after a new connection. The same happens when `*IDN?` or `describe` gets no answer at all. The node keeps its session, but is not recorded until someone notices. This is so today, but matters more once the service connects to every known node right at its start.

The client therefore repeats the whole handshake on the open connection, first after 5 s, then after twice as long each time, up to 60 s, without a limit. The delay starts over with a new connection and after a successful handshake.

- **Every error class is retried,** also those the spec calls persisting. There is nothing to fall back to without a description, and a node can be reconfigured or finish its start. One request a minute costs little.
- **The node stays `:could_not_initialize` until the handshake succeeds.** Going through `:disconnected` and `:connected` with every attempt would make the pages flicker and set a new time of disconnection.
- **The last error is kept in the node's state** (`handshake_error`: class and text, `nil` if there was no answer), so the dashboard can show it: in the connection steps of a node without data, and in the banner above the data of a known one. Today the steps say that the node did not answer, also when it did. Only a new error is logged as a warning, a repeated one at debug level.
- **The request is `describe`, as the spec has it.** The client sent `describe .` up to 0.5.4, in the handshake and in `describe/1`. The spec has the dot only in the answer. This makes the client correct, but solves no known problem: a node has to accept extra values after `describe` and ignore them, and frappy answers both forms.

While an attempt waits for an answer, the state machine does not answer `NodeManager`, for up to 15 s per request. The sync handles this as in decision 3, and the pauses between the attempts are long enough for it to get an answer.

*Alternatives:*
- **Going on with the stored description.** It is there after a restart. But the node may have been reconfigured, and its values would be stored in the wrong session.
- **Closing the connection and opening it again.** The client does this for a lost connection already, but the pages would show the node as disconnected, and a node with few connections may not have the old one free yet.

A missing answer to `activate` is a different case, as the values can then be polled. See [secant-client#32](https://github.com/Bilchreis/secant-client/issues/32).

## Risks / Trade-offs

- **[Nodes that are gone stay in the list]** A restart used to clear them. Their sessions stay active and are exempt from the retention until closed. → The dashboard can close disconnected nodes, also a whole group at once. The guide says so.
- **[Two copies record for a moment]** The lock does not guard the writes. A copy that is cut off or suspended while another takes over goes on until it reaches the database again, and then stores its buffer. The same can happen if a stop takes longer than a few seconds. Readings of that time can be stored twice. → It needs a second copy and a failure at the same time. The spans stay right, as neither copy touches a live span of the other. Dropping the buffer instead could lose values nobody else has.
- **[Another copy came and went]** If another copy takes over while this one is cut off, and has ended before this one reaches the database again, this one goes on without having waited. A session the other copy started meanwhile for a new device is then archived, and the device gets a new one once it is connected here. → No reading is lost. The spans are right again after the next heartbeat.
- **[The database is away when the container starts]** The migrations run before the service and fail, so there is no page that says so. Docker starts the container again until the database is there. → As today.
- **[A version without the lock]** An older version next to this one ignores the lock and interferes as before. → The guide says to stop the old one first, which `docker compose` does.
- **[Migrations are not locked]** A waiting copy of a newer version has already migrated the database under the one that records. → The guide says not to start a newer version next to a running one. The change about updates has to solve it.
- **[A connection pooler]** One that shares connections between transactions, such as PgBouncer in that mode, breaks the lock. → The supplied deployment has none. The guide names it.
- **[A session keeps the record an older version stored]** If a release stores more from a description, a continued session lacks it until its description changes. → The same is true of archived sessions today. A release that needs it has to fill it in with its migration.
- **[Another device with the same address and an identical description]** It continues the session of the first. → This is so today when the service keeps running.
- **[Several acquisitions during one pause]** A controller that is fetched at cycle end gives no id with its data. If another acquisition ended during the pause, its data is stored with the cycle that was open before. → This is so today after a disconnect. Such cycles are marked as caught up.
- **[When an offline node was lost]** The client only knows the time of the restart, so a node that is off is shown as disconnected since then. → The recording spans hold the real end, and the plots use them.
- **[A copy of the database connects to real devices]** The service now connects to the node of every active session, also with discovery off. A restored backup on a test machine does this too. → The guide says to archive the active sessions in the copy first, and how.
- **[Closing a node while the database is away]** The dashboard reports it as closed, but its session is archived only by a later sync. A restart before that connects the node again. → Close it once more.
- **[Atoms from the stored description]** The client decodes descriptions with atom keys. → They are the same atoms the node's own description creates.

## Migration Plan

There is no database migration, and hypertable data is not touched.

1. Release `secant_client` 0.6.0.
2. Release the service with it.
3. At the first update, stop the old container with `docker compose stop -t 90 secop-service`, since it was created without the grace period. The old version closes its spans, and leaves its sessions active.
4. The new version continues these sessions already at its first start.

**Going back** to an earlier version works without steps, as long as this one is stopped first: it archives the active sessions and starts new ones, as it does today.
