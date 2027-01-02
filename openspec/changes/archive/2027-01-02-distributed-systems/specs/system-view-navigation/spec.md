# Spec Delta

## MODIFIED Requirements

### Requirement: Top-level systems
A top-level system SHALL be a `systems` entry of a node with running services that is no other entry's subsystem, as on the Systems page. A distributed system SHALL be a top-level system of its own, and the parts it is assembled from SHALL NOT be top-level systems. A top-level system SHALL be openable when it has a view or one of its subsystems, at any depth, has one. Only openable top-level systems SHALL get a tab. A subsystem shared by several systems SHALL count under the first that reaches it, as on the Systems page. A subsystem in both a system of the node's own and a part of an assembled one SHALL count under the node's own.

#### Scenario: Top-level system with a view
- **WHEN** node `192.168.178.21:10801` declares `gas_dosing` (`RockitGasDosing:0`), which has a view, with subsystems `mfc_1` … `mfc_10`
- **THEN** `gas_dosing` gets a tab, and none of its subsystems does

#### Scenario: Top-level system whose subsystem has the view
- **WHEN** `mag5t` (`VectorMagnet:0`) has no view and its subsystem `mag5t_x` (`PowerSupply:0`) has one
- **THEN** `mag5t` gets a tab

#### Scenario: No view anywhere in the tree
- **WHEN** `cryo1` has no view and none of its subsystems has one
- **THEN** `cryo1` gets no tab and stays listed on the Systems page

#### Scenario: Distributed system
- **WHEN** nodes A and B both contribute to `hotel1`, which has a view
- **THEN** `hotel1` gets one tab, and neither node's part gets a tab

#### Scenario: Parts that do not fit together
- **WHEN** the parts of `hotel1` on nodes A and B do not fit together, and each has a view of its own
- **THEN** each part gets a tab with its node

### Requirement: System tabs
The live view SHALL show a row of tabs above its header, one per equipment id and local name among the openable top-level systems of all nodes with running services. A tab SHALL stand for the node on screen if that is one of its nodes, otherwise for its primary node. It SHALL show the system's local name, that node's equipment id and address, and whether it is connected. A distributed system SHALL have a tab of its own, which shows the number of its nodes instead, and whether all of them are there and connected.

#### Scenario: Systems on two nodes
- **WHEN** node A declares `gas_dosing` and node B, with another equipment id, declares `mag5t`, both openable, and the live view of `gas_dosing` is open
- **THEN** the view shows tabs for `gas_dosing` and `mag5t`, each with its node

#### Scenario: Several top-level systems on one node
- **WHEN** node A declares the openable top-level systems `gas_dosing` and `reactor`, and node B, with another equipment id, declares `mag5t`
- **THEN** the view shows one tab each for `gas_dosing` and `reactor`, both with node A, and one for `mag5t` with node B

#### Scenario: Same system on several nodes
- **WHEN** 27 nodes with equipment id `sim_reactor_cell` declare the openable system `reactor`, one of them connected
- **THEN** the view shows one `reactor` tab, with the address of the connected node

#### Scenario: Same name on another equipment id
- **WHEN** nodes with the equipment ids `lab_a` and `lab_b` both declare the openable system `reactor`
- **THEN** the view shows two `reactor` tabs

#### Scenario: Tab of a distributed system
- **WHEN** three nodes contribute to `hotel1` and one of them disconnects
- **THEN** the `hotel1` tab shows 3 nodes and that not all of them are connected

#### Scenario: Node's own system next to a distributed one
- **WHEN** the temperature node declares its own `temperature_control` and contributes to `HZB_sotex_hotel1`, both openable
- **THEN** the tabs show both, whichever of them is on screen

### Requirement: Navigation follows the nodes
The tabs and the menu SHALL update without a reload when a node's services start or stop, when a node's description changes, when a node connects or disconnects, when a node is closed, and when a distributed system gains or loses a node. None of these SHALL change which system and node are on screen. The system on screen SHALL keep its tab while its page is open, whatever its node does.

#### Scenario: Node connects
- **WHEN** the live view of `gas_dosing` is open and a node declaring the openable system `mag5t` gets its services started
- **THEN** a `mag5t` tab appears without a reload

#### Scenario: Node's services stop
- **WHEN** the services of node B stop
- **THEN** the `mag5t` tab goes away unless another node of the same equipment id declares `mag5t`, and the view on screen is unaffected

#### Scenario: Own node's services stop
- **WHEN** the live view of `gas_dosing` is open and the services of node A stop
- **THEN** the `gas_dosing` tab stays and is marked current

#### Scenario: Another node of the group connects
- **WHEN** the live view of `reactor` on a disconnected node is open and a node with the same equipment id and system connects
- **THEN** the view on screen stays, and its tab says that 1 node is online

#### Scenario: System on screen becomes part of an assembled one
- **WHEN** the page of node A's `hotel1` is open and node B starts contributing to `hotel1`
- **THEN** a tab for the distributed `hotel1` appears, and node A's tab stays, marked current, until the user leaves the page
