# Spec Delta

## Purpose

Keeps one recording session per node and description across restarts of the service, so that an update, a crash or a reboot in the middle of an experiment costs a visible pause and not the session. Also keeps several copies of the service on one database from recording at the same time.

## ADDED Requirements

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

### Requirement: One copy records per database
Of several copies of the service that use the same database, one SHALL connect to nodes and record them. The others SHALL NOT connect to nodes, and SHALL NOT start, continue or end sessions, recording spans or acquisition cycles. Only when a copy is cut off or suspended while another takes over MAY both record, until the first reaches the database again. Copies that use different databases of one database server SHALL NOT affect each other.

#### Scenario: Second copy started
- **WHEN** a second copy of the service starts on the database of one that is recording
- **THEN** the first keeps recording into its sessions without a gap, and the second connects to no node and archives no session

#### Scenario: Second copy that can't run
- **WHEN** a second copy starts on the same host and fails because its port is taken
- **THEN** the sessions and recording spans of the first are unchanged

#### Scenario: One database per lab
- **WHEN** two copies use two databases on the same database server
- **THEN** both record

### Requirement: A waiting copy says so
A copy that does not record SHALL serve its pages with the stored data. They SHALL say that it does not record, and why: another copy is recording, the database can't be reached, or recording is about to start. It SHALL refuse to connect to a node, to scan for nodes, and to forget nodes of a distributed system.

#### Scenario: Dashboard of a waiting copy
- **WHEN** a user opens the dashboard of a copy that waits for another one
- **THEN** it says that another copy of the service is recording into this database, and nodes can't be connected or scanned for

#### Scenario: Stored data in a waiting copy
- **WHEN** a user opens a recorded session in a waiting copy
- **THEN** its data is shown

### Requirement: A waiting copy takes over
When the recording copy has ended, a waiting copy SHALL start recording by itself and continue the active sessions, as after a restart. With the database reachable it SHALL start to connect within a minute after the recording copy has ended or its host was lost. The time between SHALL be recorded as a gap.

#### Scenario: Recording copy stopped
- **WHEN** the recording copy is stopped while another one waits
- **THEN** the other one connects to the nodes within a minute and records them into the same sessions, and an open dashboard shows them without a reload

#### Scenario: Recording copy killed
- **WHEN** the recording copy is killed while another one waits
- **THEN** the other one takes over, and the spans left open are closed at their last heartbeat with reason `interrupted`

### Requirement: Losing the database does not stop recording
A recording copy that loses its connection to the database SHALL keep recording into its buffers. Once the database is back it SHALL go on, unless another copy has the right to record by then. In that case it SHALL store what it has received, stop recording and wait.

#### Scenario: Database restarts
- **WHEN** the database is away for up to a minute while one copy records and another one waits
- **THEN** the first copy keeps recording without a gap, and the second keeps waiting

#### Scenario: Short network failure with one copy
- **WHEN** the only copy loses its connection to the database for 10 seconds, and the database still counts the lost connection as open
- **THEN** it keeps recording without a gap

#### Scenario: Another copy took over
- **WHEN** the recording copy can't reach the database, another copy takes over, and the first reaches the database again
- **THEN** the first stores its buffered readings, disconnects from its nodes and shows that another copy is recording
