# session-continuity Specification

## Purpose
Keeps one recording session per node and description across restarts of the service, so that an update, a crash or a reboot in the middle of an experiment costs a visible pause and not the session.

## Requirements

### Requirement: Sessions continue after a restart
When the service starts and a node of an active session reports the description that session was stored with, the node SHALL be recorded into that session again. This SHALL hold after a clean stop, after a kill, and when only the part that connects and records restarts. The session SHALL stay active throughout.

#### Scenario: Clean restart
- **WHEN** the service is stopped and started while a node is recorded, and the node's description is unchanged
- **THEN** new readings are stored in the same session, no new session is created, and the session was never archived

#### Scenario: Service killed
- **WHEN** the service is killed and started again
- **THEN** the node is recorded into the same session

#### Scenario: Recording part restarts alone
- **WHEN** the part of the service that connects to nodes and records them restarts while the web interface keeps running
- **THEN** every node with an unchanged description is recorded into its previous session

#### Scenario: Restarted twice
- **WHEN** the service is restarted again before a node was reached
- **THEN** the node still continues its session once it is reached

#### Scenario: New version of the service
- **WHEN** the service is started in a newer version that reads descriptions differently, and the node sends the same description as before
- **THEN** the session continues

### Requirement: A changed description starts a new session
When a node reports a description other than that of its active session after a restart, the node SHALL be recorded into a new session, and the previous one SHALL be archived. No reading SHALL be stored in the previous session after the restart.

#### Scenario: Description changed during the pause
- **WHEN** a node is reconfigured while the service is stopped
- **THEN** after the start its previous session is archived and a new one is active

#### Scenario: Changed twice, then the recording part restarts
- **WHEN** a node changed its description while the service ran, and the recording part restarts afterwards
- **THEN** the session of the latest description continues, and the earlier one stays archived

### Requirement: Known nodes are connected at start
At start the service SHALL connect to the node of every active session by its stored address, without waiting for discovery or a user.

#### Scenario: Node connected by hand
- **WHEN** a node that discovery can't reach was connected by hand, and the service restarts
- **THEN** the node is connected and recorded again without any action

#### Scenario: Discovery answers first
- **WHEN** a known node answers a discovery scan before the service has connected to it by itself
- **THEN** it is connected once, and continues its session

#### Scenario: Slow handshake
- **WHEN** a known node takes longer than usual to answer after the start
- **THEN** it is recorded within a minute after it has answered, and not only at the next periodic check

#### Scenario: No stored description
- **WHEN** an active session has no stored description to compare with
- **THEN** its node is connected and recorded into a new session

### Requirement: A node that is off keeps its session
When a known node can't be reached at start, the service SHALL show it as disconnected, keep its session active and keep trying to connect.

#### Scenario: Node comes back later
- **WHEN** a node is off when the service starts, and is switched on an hour later with the same description
- **THEN** it is recorded into the same session

#### Scenario: One node off
- **WHEN** one of several known nodes can't be reached at start
- **THEN** the others are recorded within 10 seconds after they could be reached

### Requirement: A node that does not answer properly is asked again
When a node accepts the connection but answers the identification or the request for its description with an error, or not at all, the service SHALL repeat both on the open connection, at least once every two minutes, until the node answers or is closed. The session of a known node SHALL stay active meanwhile, and nothing SHALL be recorded into it before the node has sent its description. The dashboard SHALL show the error the node sent.

#### Scenario: Node still starting
- **WHEN** a known node answers the request for its description with an error after the service starts, and a minute later with an unchanged description, on the same connection
- **THEN** it is recorded into its session without any action, within two minutes after it could answer

#### Scenario: Reconfigured meanwhile
- **WHEN** such a node finally sends a changed description
- **THEN** its previous session is archived and a new one is active, and no reading is stored in the previous one

#### Scenario: Error shown
- **WHEN** a node answers the request for its description with an error
- **THEN** the dashboard shows it as not answering, with the text of the error, and says that it is asked again

#### Scenario: Closed while not answering
- **WHEN** a node that does not answer properly is closed on the dashboard
- **THEN** it is not asked again, and its session is archived

### Requirement: A node whose connection keeps failing inside the service is tried again
When the part of the service that talks to a node fails repeatedly and gives up, the service SHALL start it again by itself, with pauses that grow to no more than a minute, until it works or the node is closed. The session SHALL stay active meanwhile, and the time without a connection SHALL be a gap in the recording.

#### Scenario: Works again
- **WHEN** the connection of a node was given up, and the node then behaves properly with an unchanged description
- **THEN** it is recorded into the same session within about a minute, without any action

#### Scenario: Closed meanwhile
- **WHEN** such a node is closed before it is started again
- **THEN** it is not started again, and its session is archived

### Requirement: Closed nodes stay closed
A node that was closed SHALL NOT be connected again because of its earlier session. Its session SHALL NOT continue.

#### Scenario: Closed before the restart
- **WHEN** a disconnected node is closed on the dashboard and the service restarts
- **THEN** the service does not try to connect to it, and its session stays archived

#### Scenario: Discovered again
- **WHEN** a closed node is found by discovery after the restart
- **THEN** it is recorded into a new session

### Requirement: No start without the known sessions
If the active sessions can't be read when recording starts, the service SHALL try again, and SHALL NOT start recording nodes as if there were none. No session SHALL be archived because of it.

#### Scenario: Database starts late
- **WHEN** the database becomes reachable 10 s after recording was to start
- **THEN** the sessions continue as after any restart

#### Scenario: Database stays away
- **WHEN** the database can't be reached for minutes
- **THEN** recording does not start, and once the database is back and the service runs, the sessions continue

### Requirement: A clean stop stores what was received
On a clean stop the service SHALL store the readings it has received before it ends, if the database is reachable, also while a browser is connected or a download is running. The supplied deployment SHALL give it at least 75 s for this.

#### Scenario: Stop during an export
- **WHEN** the supplied container is stopped while a long export is being downloaded and nodes are recorded
- **THEN** every reading received up to the end of the recording spans is stored, and the spans are closed

### Requirement: A second start on the same port does no harm
When the service is started while its web port is taken or can't be opened, it SHALL end before it connects to a node or changes a session, a recording span or an acquisition cycle, and say why in its log.

#### Scenario: Started twice
- **WHEN** the service is started a second time on the same host and port
- **THEN** the second one ends and names the port, and the sessions and recording spans of the first are unchanged

#### Scenario: Port that is not allowed
- **WHEN** `PORT` is 443 and the service has no right to open it
- **THEN** the service ends and says so, and no node was connected

### Requirement: Losing the database does not stop recording
When the service loses its connection to the database, it SHALL keep recording into its buffers, and store them once the database is back.

#### Scenario: Database restarts
- **WHEN** the database is away for up to a minute while nodes are recorded
- **THEN** the recording goes on without a gap

### Requirement: A new session holds only values of its own description
When a node reconnects with a changed description, its new session SHALL contain only values the node sent after the reconnect. A value the node sends again with its earlier timestamp SHALL be stored with that timestamp.

#### Scenario: Node sends new values
- **WHEN** a node reconnects with a changed description and sends its current values, at once or after some seconds
- **THEN** the new session has these values and none from before the reconnect

#### Scenario: Parameter with an error
- **WHEN** a parameter had a value before, and after the reconnect with a changed description the node only reports an error for it
- **THEN** the new session has no reading of this parameter

#### Scenario: Node repeats an unchanged value
- **WHEN** the node sends a value again after the reconnect, with the timestamp it had before
- **THEN** the new session has this value with that timestamp

#### Scenario: Description unchanged
- **WHEN** a node reconnects with the same description
- **THEN** its session continues, and a reading it repeats exactly (the same timestamp, value and qualifiers) is not stored twice

### Requirement: A node in a handshake holds up no page
Pages SHALL show the last known state of every node without waiting for the node, also while it is slow to answer its identification or the request for its description.

#### Scenario: Dashboard during a handshake
- **WHEN** the dashboard is opened while a known node that had been recorded before takes 10 s to answer the request for its description
- **THEN** the page shows at once all nodes, and that node with its name and as connecting

#### Scenario: First handshake
- **WHEN** a node is connected for the first time, and the dashboard is opened before it has answered
- **THEN** the node is shown with its address and as connecting, not as disconnected

#### Scenario: Connection process crashed
- **WHEN** the process that holds the connection to a node has crashed, and the new one is in a handshake with the node
- **THEN** no page shows the node as connected, whether it was open before or is opened then
