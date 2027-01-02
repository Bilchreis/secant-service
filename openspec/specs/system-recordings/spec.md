# system-recordings Specification

## Purpose

Lets users find what was recorded of a system without knowing which nodes it consisted of, whether the system belongs to one node or is spread over several, and whether or not it is running now.

## Requirements

### Requirement: Recordings by node or by system
The Recordings page SHALL let the user switch between a list of node sessions and a list of systems. Each list SHALL have its own address. The list of node sessions SHALL be the one that opens from the main navigation.

#### Scenario: Switching to systems
- **WHEN** the user opens Recordings and chooses *Systems*
- **THEN** the list of systems is shown at `/browse/systems`, with *Systems* marked as chosen and Recordings still marked in the main navigation

#### Scenario: Switching back
- **WHEN** the user chooses *Nodes*
- **THEN** the list of node sessions is shown with its tabs, trash and favourites as before

### Requirement: One row per system
The list of systems SHALL have one row per system that a stored session declares and that no other system of that session contains. Systems of one node SHALL be the same system when their equipment id and local name are the same, at whatever address the node was. A row SHALL show the name, the system reference, the equipment id or the number of nodes, the number of recordings and when the last one was.

#### Scenario: Node on changing ports
- **WHEN** `sim_reactor_cell` was recorded 92 times on different ports, each time declaring `reactor_cell`
- **THEN** the list has one row for `reactor_cell` of `sim_reactor_cell`, with 92 recordings

#### Scenario: Same name on different equipment
- **WHEN** nodes with the equipment ids `lab_a` and `lab_b` both declared `gas1`, and it is no distributed system
- **THEN** the list has a row for each

#### Scenario: Subsystem
- **WHEN** `gas_dosing` contains `mfc_1` in all recorded sessions
- **THEN** `mfc_1` has no row

#### Scenario: Nothing recorded
- **WHEN** no stored session declares a system and no distributed system is remembered
- **THEN** the page says so and leads to the list of nodes

### Requirement: Distributed systems have one row
A remembered distributed system SHALL have one row, whether or not any of its nodes is running. The sessions that contributed to it SHALL NOT be counted or listed as recordings of a system of their node with the same name.

#### Scenario: Hotel of three nodes
- **WHEN** three nodes contributed to `hotel1`, in 44 sessions that form 7 runs
- **THEN** `hotel1` has one row with 3 nodes and 7 recordings, and none under the equipment ids of its nodes

#### Scenario: Other systems of a contributing node
- **WHEN** one of these nodes also declares `potentiostat_channel1` outside of `hotel1`
- **THEN** `potentiostat_channel1` has a row of its own

#### Scenario: Node kept out
- **WHEN** a session declared `hotel1` but never became part of the distributed system
- **THEN** it is listed as a recording of `hotel1` of its own node

### Requirement: Order of the systems
Systems that are being recorded SHALL come first, then the others by the end of their last recording, the latest first, and those without recordings last. The start of a session SHALL stand in for an end that is not known. Systems equal in this SHALL be ordered by name, numbers by their value. A list that is too long SHALL be shortened, keeping every system reachable.

#### Scenario: Running for weeks
- **WHEN** `hotel1` has been recording for three weeks, and `gas1` was recorded for five minutes this morning
- **THEN** `hotel1` is listed before `gas1`

#### Scenario: Service stopped without notice
- **WHEN** the service was killed while recording `gas1`, and the end of that recording was never stored
- **THEN** `gas1` does not count as being recorded; its recording ends when the node was last known to be recorded

#### Scenario: Session taken up again
- **WHEN** a node returned with the session it had before a newer one began
- **THEN** the older session, being recorded now, is the latest recording

### Requirement: The recordings of a system
A row SHALL open to the recordings of its system, newest first, each with its start and its length, or that it is still recording. A recording SHALL be a session for a system of one node, and a run for a distributed system. The system that is open SHALL be kept in the page address. A list that is too long SHALL be shortened, keeping every recording reachable.

#### Scenario: Opening a row
- **WHEN** the user opens the row of `reactor_cell`
- **THEN** its recordings are listed under it, and reloading the page shows the same

#### Scenario: Address of a system far down the list
- **WHEN** an address names a system that the shortened list does not reach
- **THEN** the list is long enough to show it, with its row open

#### Scenario: Address of an unknown system
- **WHEN** an address names a system that is not listed
- **THEN** the list is shown with no row open

#### Scenario: Nodes of a run
- **WHEN** the user opens the row of the distributed system `hotel1`
- **THEN** each run is listed with the nodes that were recorded in it

#### Scenario: Session from before lengths were recorded
- **WHEN** a session has no record of when its node was being recorded
- **THEN** it is listed with its start and without a length

### Requirement: Opening a recording
A session SHALL lead to the historical view of the system in it, or when only a subsystem has a view, to that of the first one. With neither, it SHALL be marked "no view" and lead to the recording of its node. A run SHALL lead to the history of the system at the end of that run, which explains itself where it has no view.

#### Scenario: Session
- **WHEN** the user chooses a recording of `reactor_cell`, which has a view
- **THEN** `/browse/node/<uuid>/systems/reactor_cell` opens

#### Scenario: Run
- **WHEN** the user chooses the run of `hotel1` that ended on Tuesday evening
- **THEN** the history of `hotel1` opens at the end of that run

#### Scenario: Run that ended in a conflict
- **WHEN** a run of `hotel1` ended while two of its nodes contradicted each other
- **THEN** it still leads to the history at its end, where the page gives the reason and the user can move to an earlier time that has a view

#### Scenario: Older description without a view
- **WHEN** the system has a view, but in an old session it lacks a module that the view requires
- **THEN** that recording is marked "no view" and leads to the recording of its node

### Requirement: Systems without a view
A system SHALL be listed greyed out and marked "no view" when neither it nor a subsystem has a view: for a system of one node in its latest recording, for a distributed one when no loaded definition gives a view for any of those declared in its last run. One without recordings SHALL NOT be marked. It SHALL still open to its recordings. When system definitions are loaded, the marks SHALL follow without a reload.

#### Scenario: No definition
- **WHEN** no system definition gives a view for `heating` or its subsystems
- **THEN** its row is greyed out and says "no view"

#### Scenario: Distributed system that lacks a part
- **WHEN** a definition gives a view for `hotel1`, and in its last run a required node was missing
- **THEN** its row is not greyed out, and the history of that run says what is missing

#### Scenario: View added later
- **WHEN** the page is open and a definition with a view for `heating` is loaded
- **THEN** the row of `heating` is no longer greyed out, and its earlier recordings lead to its history

### Requirement: Recordings in the trash
Sessions in the trash SHALL NOT be counted or listed. A run SHALL be made up of the sessions that are not in the trash. A system of one node without any other session SHALL NOT be listed.

#### Scenario: Only session trashed
- **WHEN** the only session that declares `gas1` is moved to the trash
- **THEN** `gas1` is no longer listed, and it is listed again once the session is restored

#### Scenario: Part of a run trashed
- **WHEN** one of three sessions of a run is moved to the trash
- **THEN** the run is still listed, with the nodes of the other two

#### Scenario: Remembered system with nothing left
- **WHEN** every session of the distributed system `hotel1` was purged or is in the trash, and it is still remembered
- **THEN** it is listed last, without recordings and without the mark "no view", so that it can be forgotten

### Requirement: Forgetting a distributed system from the list
The row of a distributed system of which at most one node is connected SHALL let the user forget the system, after confirming it (`distributed-systems`). Its sessions SHALL then be listed as recordings of a system of their nodes. The row SHALL show which nodes belong to the system.

#### Scenario: Setup taken apart
- **WHEN** none of the nodes of `hotel1` is running, and the user forgets it in the list
- **THEN** its row is replaced by one per equipment id that declared `hotel1`

#### Scenario: System in use
- **WHEN** two nodes of `hotel1` are connected
- **THEN** its row does not offer to forget it

### Requirement: The list follows the nodes
The list SHALL update without a reload when a node's services start or stop, and when a distributed system is remembered or forgotten. Any other change to what is stored about recordings SHALL show within 30 seconds. The open row SHALL stay open while its system is listed.

#### Scenario: Recording begins
- **WHEN** the list is open and a node declaring `gas1` connects with a new session
- **THEN** `gas1` moves to the systems being recorded, with one more recording

#### Scenario: Connection lost
- **WHEN** the list is open, the only node being recorded loses its connection, and the end of its recording is stored
- **THEN** within 30 seconds its system no longer counts as being recorded

### Requirement: The list does not hold up the page
The page SHALL appear before the systems have been read, and SHALL say that they are being read. When reading fails, it SHALL say so and offer to try again. The number of database queries SHALL NOT grow with the number of sessions or systems.

#### Scenario: Slow database
- **WHEN** reading the systems takes three seconds
- **THEN** the page shows its switch at once and the list when it is there

#### Scenario: Database unavailable
- **WHEN** the systems cannot be read
- **THEN** the page says so, and shows them after a successful retry
