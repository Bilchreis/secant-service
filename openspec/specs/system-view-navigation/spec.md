# system-view-navigation Specification

## Purpose
Lets the user move between the live views of SECoP systems without leaving the live view: tabs for the top-level systems of every connected node, like the dashboard's node tabs, and a menu for the subsystems of the system on screen.

## Requirements

### Requirement: Top-level systems
A top-level system SHALL be a `systems` entry of a node with running services that is no other entry's subsystem, as on the Systems page. A top-level system SHALL be openable when it has a view or one of its subsystems, at any depth, has one. Only openable top-level systems SHALL get a tab. A subsystem shared by several systems SHALL count under the first that reaches it, as on the Systems page.

#### Scenario: Top-level system with a view
- **WHEN** node `192.168.178.21:10801` declares `gas_dosing` (`RockitGasDosing:0`), which has a view, with subsystems `mfc_1` … `mfc_10`
- **THEN** `gas_dosing` gets a tab, and none of its subsystems does

#### Scenario: Top-level system whose subsystem has the view
- **WHEN** `mag5t` (`VectorMagnet:0`) has no view and its subsystem `mag5t_x` (`PowerSupply:0`) has one
- **THEN** `mag5t` gets a tab

#### Scenario: No view anywhere in the tree
- **WHEN** `cryo1` has no view and none of its subsystems has one
- **THEN** `cryo1` gets no tab and stays listed on the Systems page

### Requirement: System tabs
The live view SHALL show a row of tabs above its header, one per openable top-level system of every node with running services. Each tab SHALL show the system's local name, its node's equipment id and address, and whether the node is connected.

#### Scenario: Systems on two nodes
- **WHEN** node A declares `gas_dosing` and node B declares `mag5t`, both openable, and the live view of `gas_dosing` is open
- **THEN** the view shows tabs for `gas_dosing` and `mag5t`, each with its node

#### Scenario: Several top-level systems on one node
- **WHEN** node A declares the openable top-level systems `gas_dosing` and `reactor`, and node B declares `mag5t`
- **THEN** the view shows one tab each for `gas_dosing` and `reactor`, both with node A, and one for `mag5t` with node B

### Requirement: Order of the tabs
The tabs SHALL be ordered by the number of modules each top-level system binds, largest first, across all nodes. A system's modules SHALL be the distinct modules bound by its roles and by the roles of its subsystems at any depth, each counted once. Systems with the same number SHALL be ordered by node address, then by local name in natural order.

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
- **WHEN** `cryo_1` and `cryo_2` on node A and `cryo_0` on node B each bind 5 modules, and node A's address sorts before node B's
- **THEN** the tabs read `cryo_1`, `cryo_2`, `cryo_0`

#### Scenario: A larger system connects
- **WHEN** the tabs read `mag5t`, `reactor` and a node declaring `gas_dosing` with more modules than `mag5t` gets its services started
- **THEN** the `gas_dosing` tab appears leftmost

#### Scenario: Node disconnected
- **WHEN** node B disconnects while its services keep running
- **THEN** the `mag5t` tab shows the node disconnected and stays

### Requirement: The current tab
The tab of the top-level system on screen SHALL be marked as the current page. On a subsystem's view, the tab of the top-level system containing it SHALL be marked.

#### Scenario: On a top-level system
- **WHEN** the live view of `gas_dosing` is open
- **THEN** the `gas_dosing` tab is marked current

#### Scenario: On a subsystem
- **WHEN** the live view of `mfc_3`, a subsystem of `gas_dosing`, is open
- **THEN** the `gas_dosing` tab is marked current

### Requirement: Switching with a tab
Choosing a tab SHALL open the live view of that top-level system. A tab of a top-level system without a view SHALL open the first of its subsystems that has one, in the order of the Systems page.

#### Scenario: Tab of a system with a view
- **WHEN** the user chooses the `mag5t` tab on the view of `gas_dosing`, and `mag5t` has a view
- **THEN** the page at `/systems/<node B>/mag5t` opens

#### Scenario: Another top-level system of the same node
- **WHEN** the live view of `gas_dosing` on node A is open and the user chooses the `reactor` tab, also on node A
- **THEN** the page at `/systems/<node A>/reactor` opens, the `reactor` tab is marked current, and the subsystem menu lists only `reactor` and its subsystems

#### Scenario: Tab of a system without a view
- **WHEN** `mag5t` has no view, its subsystems `mag5t_x`, `mag5t_y` and `mag5t_z` have one each, and the user chooses the `mag5t` tab
- **THEN** the page at `/systems/<node B>/mag5t_x` opens

### Requirement: Subsystem menu
The live view's header SHALL have a subsystem menu when the tree of the top-level system on screen, or containing the system on screen, holds at least two systems with a view, the top-level system included. The menu SHALL list that top-level system and its subsystems in the order of the Systems page, indented by depth, with the system on screen marked. Choosing an entry SHALL open its live view.

#### Scenario: Menu on a top-level system
- **WHEN** the live view of `gas_dosing` is open and `mfc_1` … `mfc_10` each have a view
- **THEN** the header has a subsystem menu listing `gas_dosing` and `mfc_1` … `mfc_10` in natural order, with `gas_dosing` marked

#### Scenario: Choosing a subsystem
- **WHEN** the user chooses `mfc_3` in the menu
- **THEN** the page at `/systems/<node A>/mfc_3` opens, its header's menu marks `mfc_3`, and the `gas_dosing` tab stays marked

#### Scenario: Back to the top-level system
- **WHEN** the live view of `mfc_3` is open and the user chooses `gas_dosing` in the menu
- **THEN** the live view of `gas_dosing` opens

#### Scenario: No subsystem with a view
- **WHEN** the live view of `gas_dosing` is open and none of its subsystems has a view
- **THEN** the header has no subsystem menu

### Requirement: Subsystems without a view in the menu
A subsystem without a view SHALL appear in the menu only when one of its own subsystems has a view, and then as a label that cannot be chosen. A top-level system without a view SHALL appear the same way.

#### Scenario: Container without a view
- **WHEN** `mag5t` has no view and `mag5t_x` and `mag5t_y` have one each
- **THEN** the menu shows `mag5t` as a label and `mag5t_x` and `mag5t_y` as entries under it that can be chosen

#### Scenario: Only one system with a view
- **WHEN** `mag5t` has no view and only its subsystem `mag5t_x` has one
- **THEN** the view of `mag5t_x` has no subsystem menu, since its only entry would be the page on screen

#### Scenario: Leaf without a view
- **WHEN** subsystem `mfc_4` of `gas_dosing` has no view and no subsystems
- **THEN** `mfc_4` is not in the menu

### Requirement: Navigation follows the nodes
The tabs and the menu SHALL update without a reload when a node's services start or stop, when a node's description changes, and when a node connects or disconnects. The system on screen SHALL keep its tab while its page is open, whatever its node does.

#### Scenario: Node connects
- **WHEN** the live view of `gas_dosing` is open and a node declaring the openable system `mag5t` gets its services started
- **THEN** a `mag5t` tab appears without a reload

#### Scenario: Node's services stop
- **WHEN** the services of node B stop
- **THEN** the `mag5t` tab goes away, and the view on screen is unaffected

#### Scenario: Own node's services stop
- **WHEN** the live view of `gas_dosing` is open and the services of node A stop
- **THEN** the `gas_dosing` tab stays and is marked current

### Requirement: Navigation follows a definitions load
After a successful load of the system definitions, the tabs and the menu SHALL reflect the new definitions' views.

#### Scenario: View added in the directory
- **WHEN** a definition giving a view for `VectorMagnet:0` is added to the definitions directory while the view of `gas_dosing` is open
- **THEN** after the load, the `mag5t` tab opens `mag5t` itself

### Requirement: Navigation never delays the view
Building the tabs SHALL NOT delay showing the system on screen. A node that does not answer in time SHALL be left out of the tabs until its services next report ready, and building the tabs SHALL never make the page fail.

#### Scenario: Another node stuck
- **WHEN** another node's services do not answer and the live view of `gas_dosing` is opened
- **THEN** the view of `gas_dosing` shows as fast as without the tabs, and the other node's systems are missing from the tabs

#### Scenario: Before the other nodes are read
- **WHEN** the live view is rendered before the other nodes have been read
- **THEN** the view's body, its header with the subsystem menu, and the tabs of its own node's systems show, and the other nodes' tabs appear once read
