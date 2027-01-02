# fault-isolation Specification

## Purpose

Limits how far a failure inside the service spreads: a fault in the web interface or the live plots does not touch recording, one bad value does not stop a node's recording, and the service recovers without anyone restarting it.

## Requirements

### Requirement: Web interface failures do not stop the service
A failure in the parts that prepare data for the pages, which are the system tabs and the distributed systems, SHALL NOT stop or restart the service, the recording of any node, or the other of these parts, however often it repeats.

#### Scenario: One crash
- **WHEN** the part that prepares the system tabs crashes once
- **THEN** it runs again at once, and the tabs are complete again without a reload

#### Scenario: Crash on every start
- **WHEN** the part that assembles the distributed systems crashes each time it starts, for several minutes
- **THEN** the service keeps running, all nodes are recorded without a gap, and the system tabs of single nodes keep working

#### Scenario: Pages while a part is down
- **WHEN** a page with system tabs is opened while the part that assembles the distributed systems is down
- **THEN** the page opens, without the distributed systems

### Requirement: Failed web parts come back by themselves
A part of the web interface that keeps failing SHALL be started again with growing pauses of at most one minute, without limit, until it stays up. Each failure SHALL be logged.

#### Scenario: Cause goes away
- **WHEN** a part has been failing for ten minutes and its cause goes away
- **THEN** it runs again within about a minute, without a restart of the service

### Requirement: Pages keep following the nodes
When a part of the internal messaging restarts, the system tabs and the distributed systems SHALL follow the nodes again within 5 seconds, including what changed meanwhile. A part that has just been failing repeatedly MAY take as long as its current pause.

#### Scenario: Node connects afterwards
- **WHEN** a part of the internal messaging has restarted, and afterwards a node with an openable system connects
- **THEN** its tab appears on open pages without a reload

#### Scenario: Node disconnects afterwards
- **WHEN** a part of the messaging that reports the nodes' connections has restarted, and afterwards a node disconnects
- **THEN** its tab shows it as disconnected

#### Scenario: Node stops meanwhile
- **WHEN** a node's services stop while the internal messaging is restarting
- **THEN** its tab goes away

### Requirement: Live plots do not disturb recording
A failure in the part that collects values for the live plots SHALL NOT stop or restart the storing of values, the recording spans or the recording of acquisitions of the node, however often it repeats.

#### Scenario: Plot part crashes
- **WHEN** the part that collects a node's values for the live plots crashes while the node is recorded
- **THEN** every value is stored, the recording span continues, and live plots receive new values again

### Requirement: An impossible timestamp does not stop anything
A value whose timestamp is not a possible date SHALL be stored with the time it was received, and logged. It SHALL NOT interrupt the recording of the node or break a page, whatever number the node sent as the timestamp.

#### Scenario: Absurdly large timestamp
- **WHEN** a node sends a value with the timestamp 1e308 and then goes on sending values of its other parameters
- **THEN** that value is stored with the time it was received, and every value of the other parameters is stored in one recording span

#### Scenario: Restart while the value is current
- **WHEN** the services of the node start while such a value is its current one
- **THEN** they start and record

#### Scenario: Page shows the value
- **WHEN** the dashboard with a plot of this parameter is open or is opened
- **THEN** the page shows the value and keeps working
