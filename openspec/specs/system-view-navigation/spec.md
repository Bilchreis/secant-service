# system-view-navigation Specification

## Purpose
Lets the user move between the live views of SECoP systems without leaving the live view: tabs for the top-level systems of every connected node, like the dashboard's node tabs, and a menu for the subsystems of the system on screen.

## Requirements

### Requirement: Top-level systems
A top-level system SHALL be a `systems` entry of a node with running services that is no other entry's subsystem, as on the Systems page. A distributed system SHALL be a top-level system of its own, and the parts it is assembled from SHALL NOT be top-level systems. It SHALL get a tab only while at least one of its nodes has running services. A top-level system SHALL be openable when it has a view or one of its subsystems, at any depth, has one. Only openable top-level systems SHALL get a tab. A subsystem shared by several systems SHALL count under the first that reaches it, as on the Systems page. A subsystem in both a system of the node's own and a part of an assembled one SHALL count under the node's own.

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

#### Scenario: Distributed system that is off
- **WHEN** `hotel2` is remembered, and none of its nodes has running services
- **THEN** it gets no tab, except on its own page if it was open when the last node went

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
A tab with several nodes SHALL have a button with their number that lists them below the tab, in the order and with the labels of the dashboard's dropdown: address, connection state, and when a disconnected one disconnected. The node on screen SHALL be marked. Choosing an entry SHALL open the live view of the tab's system on that node. An open list SHALL stay open while the page updates. A tab with one node SHALL have no such button.

#### Scenario: Opening the system on an older node
- **WHEN** the user opens the list of the `reactor` tab and chooses the disconnected `192.168.178.21:44715`
- **THEN** the page at `/systems/192.168.178.21:44715/reactor` opens

#### Scenario: From a subsystem
- **WHEN** the live view of `mfc_3`, a subsystem of `gas_dosing`, is open and the user chooses another node in the list of the `gas_dosing` tab
- **THEN** the live view of `gas_dosing` on that node opens

### Requirement: Order of the main navigation
The main navigation SHALL list the dashboard, the Systems page and the Recordings page in this order. The historical view of a system SHALL count as part of the Recordings page.

#### Scenario: Any page
- **WHEN** the user opens a page of the service
- **THEN** the main navigation reads Dashboard, Systems, Recordings

#### Scenario: Historical view
- **WHEN** the historical view of a system is open
- **THEN** Recordings is marked

### Requirement: Subsystem menu in the historical view
The header of a historical view SHALL have the subsystem menu of the live view, built from the description recorded at the time shown. Choosing an entry SHALL open its historical view in the same session or distributed system, at the time on screen when it is chosen, and with the session interval when that contains this time.

#### Scenario: System of one node
- **WHEN** the historical view of `gas_dosing` is open at 10:03:12, and the user chooses `mfc_3` in the menu
- **THEN** the historical view of `mfc_3` in the same session opens at 10:03:12, and its menu marks `mfc_3`

#### Scenario: Distributed system
- **WHEN** the history of `hotel1` is open at 18:10 with the interval 18:00–18:30, and the user chooses `slot1`
- **THEN** `/distributed/hotel1.slot1/history` opens at 18:10 with that interval

#### Scenario: Chosen during playback
- **WHEN** playback started at 18:00, 18:20 is on screen, and the user chooses `slot1`
- **THEN** the history of `slot1` opens at 18:20, also when playback has already moved the interval past 18:20

#### Scenario: Subsystem that came later
- **WHEN** the node of `slot2` was first recorded at 18:30, and the cursor moves from 18:10 to 18:40
- **THEN** the menu lists `slot2` from then on

#### Scenario: Time without a view
- **WHEN** the nodes recorded at the chosen time do not fit together
- **THEN** the menu keeps the entries it had, so that the user can still leave the page with it

#### Scenario: System on screen not there yet
- **WHEN** the history of `slot2` is open at a time before its node was first recorded, and only `hotel1` has a view then
- **THEN** the menu lists `hotel1`

#### Scenario: No subsystem with a view
- **WHEN** no other system in the tree of the one on screen has a view
- **THEN** the header has no subsystem menu

### Requirement: The way back from a historical view
The historical view SHALL lead back to the list of recorded systems, with the row open that lists what is on screen: that of the top-level system. For a session's part of a distributed system that is the row of the distributed one. When it cannot be told, no row SHALL be open. The view of a session SHALL also lead to the recording of its node.

#### Scenario: Subsystem of one node
- **WHEN** the historical view of `mfc_3`, a subsystem of `gas_dosing`, is open and the user goes back
- **THEN** the list of recorded systems opens with the row of `gas_dosing` of that equipment id open

#### Scenario: Part of a distributed system
- **WHEN** the historical view of the potentiostat's part of `hotel1` is open in its session, and the user goes back
- **THEN** the row of the distributed system `hotel1` is open

#### Scenario: Recording that is gone
- **WHEN** the address names a session that was deleted, and the user goes back
- **THEN** the list opens with no row open

#### Scenario: To the node
- **WHEN** the historical view of `gas_dosing` is open at an interval
- **THEN** a link leads to the recording of its node, with that interval

### Requirement: One icon for systems
Wherever systems are marked with an icon, distributed systems SHALL have the same one as systems of one node. A distributed system SHALL be told apart by the number of nodes that belong to it, shown with the icon and available to screen readers. The icon SHALL NOT stand for anything else.

#### Scenario: Link to the whole system
- **WHEN** a page of a node's part links to all of `hotel1`, which has three nodes
- **THEN** the link has the icon of systems and the number 3

#### Scenario: Link to the dashboard
- **WHEN** the live view of a system links to its node's dashboard
- **THEN** the link has another icon than systems have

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
