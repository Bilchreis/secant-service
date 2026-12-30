# Spec Delta

## MODIFIED Requirements

### Requirement: Spans left open are closed at their last heartbeat
When a session's span tracking starts, a span left open SHALL be closed at its last-alive time with reason `interrupted`. A span whose last-alive time is less than 45 seconds old SHALL instead be kept open and carried on, if recording is still possible and the span was opened since the recording part of the server last started. When a span can't be opened because another copy of the service has opened one since, that one SHALL NOT be changed while it is alive. No span SHALL open before the left-open span has been read. A span left open by a server kill or power loss stays open until its session continues; plots treat it as ended at its last-alive time.

#### Scenario: Tracking killed and restarted later
- **WHEN** the span tracking is killed and starts again 2 minutes later while the node stays connected
- **THEN** the span that was open is closed at its last heartbeat with reason `interrupted`, and a new span opens

#### Scenario: Tracking restarts at once
- **WHEN** the span tracking of a session crashes and restarts within a few seconds while the node stays connected
- **THEN** the span that was open stays open under the same id, and no gap is recorded

#### Scenario: Server killed and restarted at once
- **WHEN** the server is killed while a node is recorded, is running again 10 seconds later, and the session continues
- **THEN** the span that was open is closed at its last heartbeat with reason `interrupted`, a new span opens, and the time between them is a gap

#### Scenario: Server stopped and started
- **WHEN** the server is stopped cleanly while a node is recorded, is started again, and the session continues
- **THEN** the session has a span closed with reason `stopped` and a new open span, and the time between them is a gap

#### Scenario: Node off after the restart
- **WHEN** the server was killed and its session continues, but the node can't be reached
- **THEN** the span that was open is closed at its last heartbeat with reason `interrupted`, and no new span opens until values arrive
