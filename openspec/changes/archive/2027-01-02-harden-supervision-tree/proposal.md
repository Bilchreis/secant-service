# Proposal

## Why

An architecture review on 2026-12-31 went through the supervision tree failure by failure. Its basic shape holds: one node's crash loop reaches neither another node nor the application, and recording waits for the database. Five places are still worth a small fix. All were reproduced on c50036d:

- **The web interface can stop the service.** The process behind the system tabs and the one behind the distributed systems are direct children of the application supervisor. Killing either four times in 0.6 s ended the application, recording included.
- **Open pages can stop following the nodes.** When a part of the messaging restarts, both processes keep running without their subscriptions. Nothing notices.
- **Live plots can interrupt recording.** When the process that batches values for the plots crashes, the database writer, the recording span and the acquisition recorder restart with it.
- **One absurd timestamp stops the recording of a node.** Above about 1.8e302 s the conversion overflows, and the writer crashes at every start. In 20 s, 42 of 823 values of another parameter of that node were stored.
- **A new session starts with values of the old description.** After a reconnect with a changed description, the last values from before are stored in the new session, with their old timestamps. This happens in normal use: in a test with a real connection it hit 2 of 3 parameters although the node sent new values at once.

No natural cause is known for the first three. They matter because the service runs for weeks without anyone watching it, and the fixes are a few lines each.

## What Changes

- A failing web helper is restarted by itself, with growing pauses, and no longer counts towards the restarts of the application.
- Both web helpers notice lost subscriptions and read again what they missed.
- A crash of the plot batching leaves the recording processes alone.
- A timestamp that is no possible date never crashes anything. The value is stored with the time it was received, as already today for smaller impossible timestamps.
- A session that starts because a node came back with another description holds only values the node sent under that description. This is a change in `secant_client`.

Nothing changes for users while nothing fails, except that new sessions no longer begin with old values. No database migration, no new setting. Old values already stored in existing sessions stay there.

**Out of scope:**

- The loss of a part of the messaging or of a registry that recording depends on. The writers affected then store nothing more until their services restart, without an error. No natural cause is known, so it is left as it is, see design.md, decision 6.
- The dashboard says "closed" when a node was closed but its session could not be archived. The archiving is retried within a minute.
- Killing the whole supervisor of the service's PubSub. Every page needs it; the application then ends and Docker starts it again.
- Impossible numbers in acquisition data: the samples of a `t` channel and the acquisition id. Only the timestamp of a report is covered.
- Stopping one node's services can hold up the others for up to about 30 s.

## Capabilities

### New Capabilities

- `fault-isolation`: how far a failure inside the service may spread, between the web interface, the live plots and recording, and that the service recovers from it by itself.

### Modified Capabilities

- `session-continuity`: a session of a changed description does not take over values of the previous one.

## Impact

- **Code:** `application.ex`, `node_services.ex`, `plot_cache.ex` (its documentation), `client_subscription.ex`, `system_nav/cache.ex`, `distributed_systems.ex`, and `util.ex` with the places that convert a node's timestamp (`reading/storage.ex`, `acquisition_recorder/common.ex`, `plot_db/builders.ex`, `value_freshness.ex`, `sparkline.ex`, `historyDB.ex`, `xy_plot/points.ex`). No new kind of process; `SecantService.BackoffSupervisor` from #336 is used.
- **`secant_client`:** `node_statem.ex` and `node_table.ex`, as a 0.6.1. Its release on hex.pm needs the user's approval. The other parts don't wait for it.
- **Development:** the dev server has to be restarted once, since the supervision tree changes.
