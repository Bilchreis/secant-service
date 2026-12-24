# Spec Delta

## MODIFIED Requirements

### Requirement: System tabs
The live view SHALL show a row of tabs above its header, one per equipment id and local name among the openable top-level systems of all nodes with running services. A tab SHALL stand for the node on screen if that is one of its nodes, otherwise for its primary node. It SHALL show the system's local name, that node's equipment id and address, and whether it is connected.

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

### Requirement: Order of the tabs
The tabs SHALL be ordered by the number of modules each tab's top-level system binds on the node the tab stands for, largest first. A system's modules SHALL be the distinct modules bound by its roles and by the roles of its subsystems at any depth, each counted once. Systems with the same number SHALL be ordered by equipment id, then by local name in natural order. Where a node has no equipment id, its address SHALL take its place.

#### Scenario: Largest system first
- **WHEN** `gas_dosing` on node A binds 23 modules through itself and its subsystems, `mag5t` on node B binds 4 and `reactor` on node A binds 2
- **THEN** the tabs read `gas_dosing`, `mag5t`, `reactor` from left to right

#### Scenario: Order across nodes
- **WHEN** `reactor` on node A (`10.0.0.1:10800`) binds 3 modules and `mag5t` on node B (`10.0.0.2:10800`) binds 7
- **THEN** the `mag5t` tab comes before the `reactor` tab

#### Scenario: Module bound twice
- **WHEN** `mag5t` maps role `main` and role `X` to the subsystem `mag5t_x`, which binds `magcur_x`, and binds no other module
- **THEN** `mag5t` counts 1 module

#### Scenario: Same number of modules
- **WHEN** `cryo_1` and `cryo_2` on node A and `cryo_0` on node B each bind 5 modules, and node A's equipment id sorts before node B's
- **THEN** the tabs read `cryo_1`, `cryo_2`, `cryo_0`

#### Scenario: A larger system connects
- **WHEN** the tabs read `mag5t`, `reactor` and a node declaring `gas_dosing` with more modules than `mag5t` gets its services started
- **THEN** the `gas_dosing` tab appears leftmost

#### Scenario: Node disconnected
- **WHEN** node B disconnects while its services keep running
- **THEN** the `mag5t` tab shows the node disconnected and stays

#### Scenario: New node of the same equipment id
- **WHEN** `cryo` of equipment id `lab_a` and `mag` of `lab_b` bind 5 modules each, and `lab_a` is started again on another port
- **THEN** the `cryo` tab stays before the `mag` tab

### Requirement: The current tab
The tab of the top-level system on screen SHALL be marked as the current page. On a subsystem's view, the tab of the top-level system containing it SHALL be marked. This SHALL hold whichever of the tab's nodes is on screen.

#### Scenario: On a top-level system
- **WHEN** the live view of `gas_dosing` is open
- **THEN** the `gas_dosing` tab is marked current

#### Scenario: On a subsystem
- **WHEN** the live view of `mfc_3`, a subsystem of `gas_dosing`, is open
- **THEN** the `gas_dosing` tab is marked current

#### Scenario: On a disconnected node of a group
- **WHEN** the live view of `reactor` on a disconnected node is open and another node of the same equipment id is connected
- **THEN** the `reactor` tab is marked current, shows the address of the disconnected node, and says that 1 node is online

### Requirement: Switching with a tab
Choosing a tab SHALL open the live view of that top-level system on the tab's primary node. A tab of a top-level system without a view SHALL open the first of its subsystems that has one, in the order of the Systems page.

#### Scenario: Tab of a system with a view
- **WHEN** the user chooses the `mag5t` tab on the view of `gas_dosing`, and `mag5t` has a view
- **THEN** the page at `/systems/<node B>/mag5t` opens

#### Scenario: Another top-level system of the same node
- **WHEN** the live view of `gas_dosing` on node A is open and the user chooses the `reactor` tab, also on node A
- **THEN** the page at `/systems/<node A>/reactor` opens, the `reactor` tab is marked current, and the subsystem menu lists only `reactor` and its subsystems

#### Scenario: Tab of a system without a view
- **WHEN** `mag5t` has no view, its subsystems `mag5t_x`, `mag5t_y` and `mag5t_z` have one each, and the user chooses the `mag5t` tab
- **THEN** the page at `/systems/<node B>/mag5t_x` opens

#### Scenario: From a stale node to the connected one
- **WHEN** the live view of `reactor` on a disconnected node is open, another node of the same equipment id is connected, and the user chooses the `reactor` tab
- **THEN** the live view of `reactor` on the connected node opens

### Requirement: Navigation follows the nodes
The tabs and the menu SHALL update without a reload when a node's services start or stop, when a node's description changes, when a node connects or disconnects, and when a node is closed. None of these SHALL change which system and node are on screen. The system on screen SHALL keep its tab while its page is open, whatever its node does.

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

## ADDED Requirements

### Requirement: Nodes without an equipment id
A system of a node without an equipment id SHALL have a tab of its own.

#### Scenario: Two nodes without an equipment id
- **WHEN** two nodes without an equipment id both declare the openable system `reactor`
- **THEN** the view shows two `reactor` tabs, each with its node's address

### Requirement: Primary node of a tab
Each tab SHALL have a primary node among its nodes, chosen as for the dashboard's node groups: the node on screen if it is connected, otherwise the first connected node in address order, otherwise the one that disconnected last.

#### Scenario: One node connected
- **WHEN** a tab stands for one connected and three disconnected nodes and none of them is on screen
- **THEN** the connected node is primary

#### Scenario: None connected
- **WHEN** the nodes of a tab disconnected at 11:05 and at 14:32
- **THEN** the one that disconnected at 14:32 is primary

### Requirement: Choosing the node of a tab
A tab with several nodes SHALL have a dropdown that lists them, in the order and with the labels of the dashboard's dropdown: address, connection state, and when a disconnected one disconnected. The node on screen SHALL be marked. Choosing an entry SHALL open the live view of the tab's system on that node. A tab with one node SHALL have no dropdown.

#### Scenario: Opening the system on an older node
- **WHEN** the user opens the dropdown of the `reactor` tab and chooses the disconnected `192.168.178.21:44715`
- **THEN** the page at `/systems/192.168.178.21:44715/reactor` opens

#### Scenario: From a subsystem
- **WHEN** the live view of `mfc_3`, a subsystem of `gas_dosing`, is open and the user chooses another node in the dropdown of the `gas_dosing` tab
- **THEN** the live view of `gas_dosing` on that node opens
