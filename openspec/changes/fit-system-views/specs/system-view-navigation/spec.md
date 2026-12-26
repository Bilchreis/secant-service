# Spec Delta

## MODIFIED Requirements

### Requirement: System tabs
The live view SHALL show a rail at its left with one tab per equipment id and local name among the openable top-level systems of all nodes with running services. A tab SHALL stand for the node on screen if that is one of its nodes, otherwise for its primary node. It SHALL show the system's local name and whether that node is connected. A distributed system SHALL have a tab of its own, which shows the number of its nodes, and whether all of them are there and connected. The rail SHALL stay in view while the view scrolls, and scroll by itself when the tabs do not fit.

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

#### Scenario: Many systems
- **WHEN** 60 systems are running and the window shows 25 tabs
- **THEN** the rail scrolls without moving the view, and the space for the view is the same as with one system

### Requirement: Order of the tabs
The tabs of the systems of one equipment id SHALL be next to each other. Within them, and between equipment ids by their first tab, the system that binds most modules on the node its tab stands for SHALL come first. A system's modules SHALL be the distinct modules bound by its roles and by the roles of its subsystems at any depth, each counted once. Systems with the same number SHALL be ordered by equipment id, then by local name in natural order. Where a node has no equipment id, its address SHALL take its place.

#### Scenario: Largest system first
- **WHEN** `gas_dosing` on node A binds 23 modules through itself and its subsystems, `mag5t` on node B binds 4 and `reactor` on node C binds 2
- **THEN** the tabs read `gas_dosing`, `mag5t`, `reactor` from top to bottom

#### Scenario: Systems of a node stay together
- **WHEN** `gas_dosing` on node A binds 23 modules, `mag5t` on node B binds 4 and `reactor` on node A binds 2
- **THEN** the tabs read `gas_dosing`, `reactor`, `mag5t`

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
- **THEN** the `gas_dosing` tab appears first

#### Scenario: Node disconnected
- **WHEN** node B disconnects while its services keep running
- **THEN** the `mag5t` tab shows the node disconnected and stays

#### Scenario: New node of the same equipment id
- **WHEN** `cryo` of equipment id `lab_a` and `mag` of `lab_b` bind 5 modules each, and `lab_a` is started again on another port
- **THEN** the `cryo` tab stays before the `mag` tab

### Requirement: Choosing the node of a tab
A tab with several nodes SHALL have a button with their number that lists them below the tab, in the order and with the labels of the dashboard's dropdown: address, connection state, and when a disconnected one disconnected. The node on screen SHALL be marked. Choosing an entry SHALL open the live view of the tab's system on that node. An open list SHALL stay open while the page updates. A tab with one node SHALL have no such button.

#### Scenario: Opening the system on an older node
- **WHEN** the user opens the list of the `reactor` tab and chooses the disconnected `192.168.178.21:44715`
- **THEN** the page at `/systems/192.168.178.21:44715/reactor` opens

#### Scenario: From a subsystem
- **WHEN** the live view of `mfc_3`, a subsystem of `gas_dosing`, is open and the user chooses another node in the list of the `gas_dosing` tab
- **THEN** the live view of `gas_dosing` on that node opens

## ADDED Requirements

### Requirement: Groups of the rail
The rail SHALL group the tabs by equipment id under a heading with the equipment id. The address of the node a tab stands for SHALL be shown with the heading when it is the same for the whole group, otherwise with each tab. A distributed system, and each node without an equipment id, SHALL have a group of its own.

#### Scenario: Potentiostat with six channels
- **WHEN** the node `sim_gamry_potentiostat` declares `potentiostat_channel1` … `potentiostat_channel6`
- **THEN** the rail shows the equipment id and address once, with the six channels below in natural order

#### Scenario: Two distributed systems
- **WHEN** `hotel1` binds 10 modules, `gas_dosing` of one node 5 and `hotel2` 2
- **THEN** the rail reads `hotel1`, `gas_dosing`, `hotel2`, with the distributed ones in groups of their own

#### Scenario: Systems on different nodes of one equipment id
- **WHEN** two nodes with equipment id `lab_a` run, one connected with `gas_dosing` and one disconnected with `reactor` only
- **THEN** both tabs are in the group `lab_a`, each with its own address

### Requirement: Collapsed rail
The user SHALL be able to collapse the rail to a strip that shows per tab its connection state and a short form of its name, and to open it again. The full name, equipment id and address SHALL be available as a tooltip and to screen readers. The current tab SHALL be marked in both forms.

#### Scenario: Collapsing
- **WHEN** the live view of `abstraction_layer` is open and the user collapses the rail
- **THEN** the view takes the space, and the strip still leads to every system and marks `abstraction_layer`

#### Scenario: Node disconnects
- **WHEN** the rail is collapsed and the node of `mag5t` disconnects
- **THEN** the strip shows that `mag5t` is not connected

#### Scenario: Stale node on screen
- **WHEN** the rail is collapsed and `reactor` is on screen on a disconnected node while another of its nodes is connected
- **THEN** the tab shows the node on screen as disconnected, and its tooltip names the connected node it opens

#### Scenario: Several nodes
- **WHEN** the rail is collapsed and `reactor` runs on several nodes
- **THEN** its tab opens the primary node, and the list of nodes is reached by opening the rail

### Requirement: The rail's form is remembered
The browser SHALL remember whether the user opened or collapsed the rail. Without a choice, the rail SHALL be open in a window at least 1800 pixels wide and collapsed below. It SHALL have that form from the first paint.

#### Scenario: First visit on a laptop
- **WHEN** a live view is opened for the first time in a window 1536 pixels wide
- **THEN** the rail is collapsed

#### Scenario: Switching systems
- **WHEN** the user opened the rail on a laptop and chooses another system
- **THEN** the rail is open on that system's view, at the same scroll position

### Requirement: The rail on phones
In a window narrower than 768 pixels the rail SHALL take no width of the view. A button on the page SHALL open it over the view, always in its open form, and choosing a system, pressing Escape or tapping beside it SHALL close it. Updates of the page SHALL NOT close it.

#### Scenario: Phone
- **WHEN** the live view of `gas_dosing` is open in a window 375 pixels wide and the user opens the rail and chooses `mag5t`
- **THEN** the live view of `mag5t` opens with the rail closed

#### Scenario: Rail collapsed on a wide window before
- **WHEN** the user collapsed the rail, and opens it in a window 375 pixels wide
- **THEN** it shows the full names

### Requirement: The rail without a view on screen
The rail SHALL also show on the page of a system that cannot open now, so that the user can still go to another.

#### Scenario: Node starting
- **WHEN** the live view of a system is opened while its node is starting and other systems are running
- **THEN** the page says that the node is starting, and the rail leads to the other systems

#### Scenario: Node starting, on a phone
- **WHEN** the same page is open in a window 375 pixels wide
- **THEN** it has the button that opens the rail
