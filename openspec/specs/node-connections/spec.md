# node-connections Specification

## Purpose

Covers how the user adds nodes by hand and gets rid of ones that are gone: closing a disconnected node ends its session and removes it from every page, while its recording is kept like any other finished one.

## Requirements

### Requirement: Connecting by hand is not limited by the number of nodes
The number of nodes listed, connected or not, SHALL NOT prevent the user from connecting a node by hand.

#### Scenario: Many stale nodes
- **WHEN** 96 nodes are listed, 95 of them disconnected, and the user connects a node by hand
- **THEN** the service connects to it

### Requirement: Which nodes can be closed
The user SHALL be able to close a node that is disconnected or that accepts the connection but does not answer the handshake. A node that is connected, paused, or in the middle of connecting SHALL NOT be closable.

#### Scenario: Disconnected node
- **WHEN** a node is disconnected
- **THEN** the dashboard offers to close it

#### Scenario: Paused node
- **WHEN** a node is connected and its live updates are paused
- **THEN** the dashboard does not offer to close it

### Requirement: Closing one node
The dashboard SHALL offer to close a closable node at its entry in the group's dropdown, and on the page while it is on screen.

#### Scenario: From the dropdown
- **WHEN** the user chooses to close `192.168.178.21:59793` in the dropdown of `sim_reactor_cell` and confirms
- **THEN** that node is closed and the other nodes of the group stay

#### Scenario: Node without a dropdown
- **WHEN** the only node with its equipment id is disconnected and on screen
- **THEN** the page offers to close it

### Requirement: Closing several nodes
The dashboard SHALL offer to close all closable nodes of a group in its dropdown, and all closable nodes of the dashboard, hidden ones included, next to the node list. It SHALL offer neither when there is nothing to close.

#### Scenario: Disconnected nodes of a group
- **WHEN** `sim_reactor_cell` has 2 online and 25 disconnected nodes and the user closes its disconnected nodes
- **THEN** the 25 are closed and the 2 online ones stay

#### Scenario: All disconnected nodes
- **WHEN** 95 of 96 nodes are disconnected and the user closes all disconnected nodes
- **THEN** only the connected node is left

#### Scenario: Nothing to close
- **WHEN** every node is connected
- **THEN** the dashboard does not offer to close all disconnected nodes

### Requirement: Confirmation
Closing SHALL ask for confirmation and do nothing until it is given. The dialog SHALL name the node, or say how many nodes of which equipment ids would be closed. It SHALL say that they are closed for every viewer, that their recordings are kept and moved to trash after the configured retention period unless marked as favourites, and that a node found again starts a new recording.

#### Scenario: Cancelled
- **WHEN** the user cancels the dialog
- **THEN** no node is closed

#### Scenario: Several nodes
- **WHEN** the user chooses to close all disconnected nodes, 25 of `sim_reactor_cell` and 31 of `sim_gas_dosing`
- **THEN** the dialog says that 56 nodes would be closed and lists both equipment ids with their numbers

### Requirement: Nodes listed in the confirmation
When several nodes would be closed, each equipment id in the dialog SHALL expand to the addresses of its nodes and when each disconnected. Each of those nodes SHALL be closable on its own from there; the dialog then stays open for the others and no longer lists that node.

#### Scenario: Which nodes would be closed
- **WHEN** the user expands an equipment id in the dialog
- **THEN** the address of each of its nodes is listed with the time it disconnected, and the list stays expanded while the page updates

#### Scenario: Close one of the listed nodes
- **WHEN** the dialog lists three nodes and the user closes one of them there
- **THEN** that node is closed at once, the dialog stays open and asks about the other two, and closes itself once none is left

### Requirement: Only the confirmed nodes are closed
Closing SHALL affect only nodes the dialog covered, and each only if it is still closable when its turn comes. The user SHALL be told how many were closed and which kept open.

#### Scenario: Node reconnects while the dialog is open
- **WHEN** the dialog covers three disconnected nodes, one of them reconnects, and the user confirms
- **THEN** two nodes are closed, the third stays connected and recording, and the user is told so

#### Scenario: Node disconnects while the dialog is open
- **WHEN** another node disconnects after the dialog opened and the user confirms
- **THEN** that node is not closed

#### Scenario: Closed by someone else
- **WHEN** two users confirm closing the same node
- **THEN** it is closed once and neither page fails

### Requirement: Closing ends the connection
After a node is closed, the service SHALL make no further attempts to connect to it on its own account. A node that is discovered again, or connected by hand, SHALL be listed again with a new recording.

#### Scenario: Closed node stays away
- **WHEN** a closed node does not come back
- **THEN** it is not listed again and no connection to its address is attempted

#### Scenario: Closed node comes back
- **WHEN** a closed node is started again at the same address and answers discovery
- **THEN** it is listed as online with a new recording, and the earlier recording is unchanged

### Requirement: The recording of a closed node
Closing SHALL end the node's session without losing readings already received. Its recording SHALL stay in the recordings list, no longer active, and from then on follow the same retention as any other finished recording.

#### Scenario: Recording kept
- **WHEN** a disconnected node with recorded data is closed
- **THEN** its recording can still be opened and exported in the recordings list and is no longer listed as active

#### Scenario: Retention starts
- **WHEN** a node that was disconnected for 40 days is closed and the retention period is 30 days
- **THEN** its recording is not moved to trash before 30 days after it was closed

#### Scenario: Node that never sent data
- **WHEN** a node that was never described is closed
- **THEN** it is removed from the list and no recording is created or changed

### Requirement: Open pages follow a closed node
A closed node SHALL disappear from the node list, the system tabs and the Systems page of every viewer without a reload. A dashboard showing it SHALL switch to the primary node of its group if one is left, otherwise to the node the dashboard would open on, and say that the node was closed.

#### Scenario: On screen, group left
- **WHEN** a disconnected `sim_reactor_cell` is on screen, another viewer closes it, and the group has an online node
- **THEN** the dashboard shows the online node and says that the other was closed

#### Scenario: On screen, last node
- **WHEN** the only listed node is closed while on screen
- **THEN** the dashboard shows that it is waiting for nodes, with the form to connect one

#### Scenario: Services restarting
- **WHEN** a node's recording services crash and are started again
- **THEN** the node stays in every node list

### Requirement: Closing does not disturb other nodes
Closing nodes SHALL NOT interrupt the connections or recordings of other nodes, and a node that takes long to close SHALL NOT delay the others or the page.

#### Scenario: Many nodes at once
- **WHEN** 95 disconnected nodes are closed while one node is recording
- **THEN** the recording has no gap and the page stays usable meanwhile
