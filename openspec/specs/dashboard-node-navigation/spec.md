# dashboard-node-navigation Specification

## Purpose

Lets the user find and open a node on the dashboard when many nodes, most of them disconnected, are listed: nodes with the same equipment id share one button, and online nodes come first.

## Requirements

### Requirement: One button per equipment id
The dashboard's node list SHALL show one button for all nodes with the same equipment id. A node whose equipment id is not known SHALL have a button of its own. The buttons SHALL be ordered by equipment id, or by address where there is none.

#### Scenario: Test nodes on many ports
- **WHEN** 27 nodes with equipment id `sim_reactor_cell` and one with `nerves_sysinfo` are listed
- **THEN** the node list shows two buttons

#### Scenario: Node not identified yet
- **WHEN** two nodes have been found but neither has sent its description
- **THEN** each has its own button, named by its address

#### Scenario: Node identified
- **WHEN** a node without an equipment id sends a description with `sim_reactor_cell`, and a `sim_reactor_cell` button exists
- **THEN** the node joins that button and its own button goes away, without a reload

### Requirement: Online nodes
A node SHALL count as online while its connection is initialized, also when its live updates are paused. Every other node SHALL count as offline.

#### Scenario: Paused node
- **WHEN** a node is connected and its live updates are paused
- **THEN** it is listed among the online nodes

#### Scenario: Node that does not answer
- **WHEN** a node accepts the connection but never answers the handshake
- **THEN** it is listed among the offline nodes

### Requirement: Primary node of a group
Each group SHALL have a primary node. It SHALL be the node on screen if that one is online, otherwise the first online node in address order. With no node online it SHALL be the one that disconnected last. Nodes that were never connected SHALL come after those that were.

#### Scenario: One node online
- **WHEN** a group has one online node and 26 offline ones
- **THEN** the online node is primary

#### Scenario: Second online node on screen
- **WHEN** two nodes of a group are online and the second in address order is on screen
- **THEN** the one on screen is primary

#### Scenario: None online
- **WHEN** a group's nodes disconnected at 11:05 and at 14:32
- **THEN** the one that disconnected at 14:32 is primary

### Requirement: The button opens the primary node
Choosing a group's button SHALL open its primary node.

#### Scenario: From another group
- **WHEN** the user chooses the button of a group with one online node
- **THEN** the dashboard shows that online node

#### Scenario: From a stale node of the same group
- **WHEN** a disconnected node is on screen, another node of its group is online, and the user chooses the group's button
- **THEN** the dashboard shows the online node

### Requirement: What the button shows
A group's button SHALL show the equipment id and the address and connection state of one node: the node on screen if it belongs to the group, otherwise the primary node. The button of the node on screen SHALL be marked as current. When the node shown is offline and others of the group are online, the button SHALL say how many are.

#### Scenario: Group not on screen
- **WHEN** a group has an online node at `192.168.178.21:10802` and is not on screen
- **THEN** its button shows `192.168.178.21:10802` as connected

#### Scenario: Stale node on screen
- **WHEN** the node on screen is disconnected and one other node of its group is online
- **THEN** the current button shows the address and state of the node on screen and says that 1 node is online

### Requirement: Choosing a node of a group
A group of several nodes SHALL have a dropdown that lists all of them and says how many there are. Each entry SHALL show the node's address and state, and the node on screen SHALL be marked. Choosing an entry SHALL open that node. A group of one node SHALL have no dropdown.

#### Scenario: Opening an older node
- **WHEN** the user opens the dropdown of `sim_reactor_cell` and chooses the disconnected `192.168.178.21:44715`
- **THEN** the dashboard shows that node with its last received values

#### Scenario: Single node
- **WHEN** only one node has equipment id `nerves_sysinfo`
- **THEN** its button has no dropdown

### Requirement: Order in the dropdown
The dropdown SHALL list the online nodes first, in address order with ports compared as numbers, then the offline ones, the last to disconnect first, and those that were never connected at the end.

#### Scenario: Online and offline nodes
- **WHEN** a group has online nodes on ports 44715 and 10802, and offline ones that disconnected at 11:05 and 14:32
- **THEN** the dropdown lists 10802, 44715, the one from 14:32, then the one from 11:05

### Requirement: Time of the disconnect
An offline node in the dropdown SHALL show when its connection was lost, in the viewer's time zone. The time SHALL stay the same while attempts to reconnect fail. A disconnected node that was never connected SHALL say so instead.

#### Scenario: Node disconnected
- **WHEN** a node's connection was lost at 14:32 and the service has tried to reconnect since
- **THEN** its entry says it has been disconnected since 14:32

#### Scenario: Paused before it disconnected
- **WHEN** a node was paused at 10:00 and its connection was lost at 14:32
- **THEN** its entry says it has been disconnected since 14:32

#### Scenario: Never connected
- **WHEN** a discovered node never accepted a connection
- **THEN** its entry says that it was never connected

### Requirement: The node on screen changes only by choice
A node connecting, disconnecting or being added to a group SHALL update the node list without a reload and SHALL NOT change which node is on screen.

#### Scenario: New test run
- **WHEN** a disconnected `sim_reactor_cell` is on screen and a new node with that equipment id connects
- **THEN** the disconnected node stays on screen, and its button says that 1 node is online

### Requirement: Hiding a group
Hiding SHALL apply to a whole group and to nodes that join it later, for as long as the page is open. Hidden groups SHALL be listed where they can be shown again.

#### Scenario: New node of a hidden group
- **WHEN** the user hides `sim_gas_dosing` and another node with that equipment id connects
- **THEN** no button for `sim_gas_dosing` appears, and it is still listed once among the hidden ones

#### Scenario: Showing a group again
- **WHEN** the user shows `sim_gas_dosing` again
- **THEN** its button is back with all its nodes

### Requirement: Node the dashboard opens on
Opened without a node in its address, or with one that is not listed, the dashboard SHALL show an online node with data if there is one. Otherwise it SHALL show the one with data that disconnected last, and with none of these any listed node.

#### Scenario: One online node among stale ones
- **WHEN** 95 disconnected nodes and one online node are listed and the user opens the dashboard
- **THEN** the online node is shown

#### Scenario: Address of a stale node
- **WHEN** the user opens the dashboard with the address of a listed, disconnected node
- **THEN** that node is shown
