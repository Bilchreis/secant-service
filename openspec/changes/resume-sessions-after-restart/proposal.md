# Proposal

## Why

Restarting the service in the middle of an experiment does more damage than the pause in recording itself. Every node gets a new session and the old one is archived, nodes connected by hand are gone until someone connects them again, and the data of an acquisition that ends around the restart can be lost. This makes every update, crash and reboot of the host a risk for a running experiment.

A pause of some seconds is acceptable, as long as the recording continues in the same session and the plots show the pause.

Once sessions continue, a second copy of the service on the same database would record into the sessions of the first. Nothing prevents that today, and already now such a copy archives the sessions of the first and closes its recording spans.

## What Changes

- **Sessions continue after a restart.** A node whose description did not change keeps its session, whether the service was stopped, was killed, or restarted only its recording part. A changed description still starts a new session.
- **Every node of an active session is connected again at start**, without waiting for discovery. This includes nodes that were connected by hand.
- **A node that is off when the service starts keeps its session.** The service keeps trying to connect, as it does today when a node disconnects while the service runs. Closing the node on the dashboard ends the session.
- **A node that is not ready yet is asked again.** One that accepts the connection but answers the request for its description with an error, or not at all, is asked again until it answers. Today it stays unrecorded until the connection drops. The dashboard shows the node's error.
- **Acquisitions continue.** A cycle that was running or not yet fetched is picked up again in its session. The cleanup at start no longer finalises such cycles before they are picked up.
- **The pause is always recorded.** The plots show it like any other gap. A recording span left open by a killed service is never carried on by the next run, however quick the restart.
- **A clean stop has time to finish.** The compose file gives the service 90 s instead of Docker's 10 s to store what it has received.
- **Only one copy of the service records into a database.** It holds a lock in the database while it runs. Another copy on the same database serves its pages but connects to no node, says so, and takes over when the first is gone. This protects against a second copy started by mistake or during an update. It is no strict guarantee when connections fail at the same moment.
- **`secant_client` 0.6** is needed. It takes the session to continue when a node is started, repeats a failed handshake, and sends `describe` as the spec has it.

### Out of scope

- **Recording without any pause**, for example by running the old and the new version side by side.
- **Updating the service:** noticing a release, approval by an operator, backups, and migrating before the old version stops. That is a change of its own (`operator-approved-updates`).
- **An admin page with login**, and the restart button on it. That is a change of its own too (`admin-page`).
- **Values a node sent during the pause.** SECoP has no way to ask for them. Only acquisition data the node still holds is fetched afterwards.
- **Recognising a node under another address.** A session belongs to a host and port, as today.
- **Nodes that send their description but don't confirm `activate`.** Trying again and polling such nodes is [secant-client#32](https://github.com/Bilchreis/secant-client/issues/32).
- **Joining sessions that earlier restarts have split.**
- **Several labs recording into one database.** The lock is for the whole database. A database server can hold one database per lab.
- **Locking the migrations.** A newer version still migrates the database when its container starts, also next to a running older one. That belongs to `operator-approved-updates`.

## Capabilities

### New Capabilities

- `session-continuity`: which session a node is recorded into after the service, or its recording part, restarted, which nodes it connects to at start, what a clean stop stores, and which copy of the service records when several use one database.

### Modified Capabilities

- `recording-spans`: a span left open by an earlier run of the service is closed at its last heartbeat when its session continues, and never carried on.
- `acquisition-recording`: unfinished cycles of a session that continues are left to its recorder; only those of ended sessions are swept.

## Impact

- **`secant_client`** (own repository, released first): a start option for a known session, remembering the current one, and two small ones that let the service start nodes and discovery itself. Also two corrections of the handshake. See design.md, decisions 1 and 8.
- **Code:** `NodeRuntime` is split, so that the part that records can be started and stopped by itself; new processes for this and for the lock. Changes to `NodeManager`, `NodeDBWriter`, `RecordingTracker`, the acquisition recorders and their finaliser, `DistributedSystems`, a read of the active sessions in `SecNodes`, the dashboard and the pulse.
- **Database:** no migration. One more connection per copy of the service, which must not go through a pooler that shares connections between transactions.
- **Deployment:** `stop_grace_period` in `docker-compose.yml`. The first stop of a container created without it needs a longer timeout by hand.
- **Behaviour to know about:** a restart no longer clears nodes that are gone. They stay on the dashboard as disconnected, and their sessions stay active, until someone closes them.
- **Docs:** `guides/getting-started.md`, `guides/system-views.md`, README.
