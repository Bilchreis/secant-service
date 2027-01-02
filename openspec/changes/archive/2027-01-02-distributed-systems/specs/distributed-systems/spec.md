# Spec Delta

## Purpose

Assembles a SECoP system from the parts that several SEC nodes declare under a shared root name (draft RFC-110), and shows and operates it in one live view, so that a setup spread over several nodes needs no proxy node.

## ADDED Requirements

### Requirement: Systems with one root name are one system
A *root* SHALL be a `systems` entry that no other entry of its node contains. Roots with exactly the same local name on two or more nodes with running services SHALL be one distributed system. A name used by a subsystem SHALL NOT connect nodes.

#### Scenario: Hotel on two nodes
- **WHEN** the potentiostat node and the temperature node each declare the root `HZB_sotex_hotel1` (`BatteryHotel:0`)
- **THEN** there is one distributed system `HZB_sotex_hotel1` with both as contributing nodes

#### Scenario: Same subsystem name in two hotels
- **WHEN** node A declares root `hotel1` with subsystem `slot1`, and node B declares root `hotel2` with subsystem `slot1`
- **THEN** nothing is assembled, and both hotels stay systems of their nodes

#### Scenario: One node only
- **WHEN** `gas_dosing` is a root on one node only, and no other node has contributed to it
- **THEN** it is a system of that node as before

### Requirement: Parts are merged by role name
The parts of a distributed system SHALL be merged from the root down by role name. The roles of all parts SHALL be roles of the assembled system, and subsystems in the same role SHALL be merged into one, whatever each node calls them. A subsystem SHALL be identified by the path of roles from the root.

#### Scenario: Slot with parts on two nodes
- **WHEN** node A maps role `slot1` of `hotel1` to its entry `slot1` with role `potentiostat`, and node B maps role `slot1` of `hotel1` to its entry `chamber_a` with role `temperature`
- **THEN** the system at `hotel1.slot1` has the roles `potentiostat` and `temperature`

#### Scenario: Subsystem shared by two roots of a node
- **WHEN** `hotel1` and `hotel2` on node A both contain its entry `gas`, and node B contributes to `gas` in `hotel1` only
- **THEN** node B's roles are in `hotel1.gas` and not in `hotel2.gas`

#### Scenario: Modules with the same name
- **WHEN** nodes A and B both have a module `controller`, in different roles of the system
- **THEN** each role leads to the module of its own node

### Requirement: Parts that do not fit together
Parts SHALL NOT be assembled when the nodes give one system different system names or versions, when two nodes provide a module for one role, when a role is a module on one node and a subsystem on another, when a role names nothing on its node, when a system contains itself, or when a root or role name is not usable in a path. Each node's part SHALL then stay a system of its node.

#### Scenario: Role provided twice
- **WHEN** nodes A and B both map role `temperature` of `hotel1.slot1` to a module
- **THEN** `hotel1` is not assembled, and the reason names the role, both nodes and both modules

#### Scenario: Two complete systems with one name
- **WHEN** two unrelated nodes each declare a complete `cryo1` (`Cryostat:0`)
- **THEN** both stay systems of their nodes with their views, and the Systems page says that `cryo1` is provided twice

#### Scenario: Different versions
- **WHEN** node A declares `hotel1` as `BatteryHotel:0` and node B as `BatteryHotel:1`
- **THEN** `hotel1` is not assembled, and the reason names both versions

### Requirement: Names that differ only in case
Roots of different nodes whose names differ only in letter case SHALL NOT be assembled and SHALL be reported on the Systems page. Role names within one system that differ only in letter case SHALL count as parts that do not fit together.

#### Scenario: Misspelt root
- **WHEN** node A declares the root `Hotel1` and node B the root `hotel1`
- **THEN** both stay systems of their nodes, and the Systems page says that the names differ only in letter case

### Requirement: Assembling never fails
Assembling SHALL never fail, whatever the nodes declare, and SHALL end in bounded time and memory. A node that is slow to answer or declares malformed systems SHALL NOT affect systems it has no part in.

#### Scenario: Subsystems that multiply
- **WHEN** a node's entries share subsystems at so many levels that the paths would run into the millions
- **THEN** the system is reported as too large and not assembled, and other systems are assembled as usual

#### Scenario: Slow node
- **WHEN** node C does not answer while nodes A and B both declare `hotel1`
- **THEN** `hotel1` is assembled from A and B, and C's part is added once C answers

### Requirement: One node per equipment id
When several nodes with running services have the same equipment id, only one of them SHALL contribute to distributed systems: the first by address of those that are connected, or the first by address if none is.

#### Scenario: Node reachable at two addresses
- **WHEN** `SOTEX_potentiostat` is connected at `localhost:10811` and at `localhost:10821`
- **THEN** the part at `localhost:10811` is assembled, and its roles do not count as provided twice

#### Scenario: Node whose address changed
- **WHEN** `SOTEX_potentiostat` is disconnected at `10.0.0.1:10811` and connected at `10.0.0.2:10811`, both with running services
- **THEN** the part at `10.0.0.2:10811` is assembled, and the system does not show the node as disconnected

### Requirement: Contributing nodes are shown
The Systems page and the live view SHALL show every node contributing to a distributed system, with whether it is connected and a link to its dashboard. The view SHALL show the whole system as live, partly connected or disconnected.

#### Scenario: One of two nodes disconnects
- **WHEN** the live view of `hotel1` is open and the temperature node disconnects while the potentiostat node stays
- **THEN** the view says partly connected and marks the temperature node disconnected

### Requirement: Missing nodes are reported
A distributed system SHALL stay one while at least one of its nodes has running services. A node that contributed since the service started and whose services stopped SHALL be shown as missing. It SHALL no longer be shown as missing when it returns, with or without its part. With no node left, the system SHALL no longer be listed.

#### Scenario: Node leaves and returns
- **WHEN** the services of the temperature node stop, and later start again with the same part
- **THEN** `hotel1` shows that node as missing in between, at the same address, and as contributing afterwards

#### Scenario: Node returns without its part
- **WHEN** the temperature node returns with a description that has no `hotel1`
- **THEN** the node is neither contributing nor missing

#### Scenario: After a restart of the service
- **WHEN** the service restarts while the temperature node is off
- **THEN** `hotel1` is a system of the potentiostat node until the temperature node connects

### Requirement: Live view of a distributed system
A distributed system and each of its subsystems SHALL be matched to views as systems of one node are, and SHALL open in a live view addressed by the root name and the roles leading to it, independent of any node's address. The view SHALL render the same body a system of one node would get.

#### Scenario: Slot view over three nodes
- **WHEN** the potentiostat, temperature and pressure nodes contribute to `HZB_sotex_hotel1`, and the user opens its `slot1`
- **THEN** the page at `/systems/distributed/HZB_sotex_hotel1.slot1` shows the `BatteryHotelSlot` view with current values from all three nodes

#### Scenario: Parts do not fit
- **WHEN** the user opens the address of a distributed system whose parts do not fit together
- **THEN** the page gives the reasons and shows the nodes

#### Scenario: Expected role on a missing node
- **WHEN** the view expects a role that only a missing node provides
- **THEN** the view stays open with that part marked as missing, and shows which node is missing

#### Scenario: Required role on a missing node
- **WHEN** the view requires a role that only a missing node provides
- **THEN** the page names the role and the missing node, and the view opens again when the node returns

### Requirement: A node's part leads to the assembled system
Opening the address of a node's part of an assembled system, or of a subsystem only that part contains, SHALL lead to the same system in the assembled one. A subsystem that a system of the node's own also contains SHALL open as a system of the node. A page that is already open when its system becomes part of an assembled one SHALL stay as it is and link to the assembled one.

#### Scenario: Old bookmark
- **WHEN** `hotel1` is assembled from nodes A and B, and the user opens `/systems/<node A>/hotel1`
- **THEN** the page at `/systems/distributed/hotel1` opens

#### Scenario: Subsystem of the part
- **WHEN** node A's entry `slot1` is only in role `slot1` of its `hotel1`, and the user opens `/systems/<node A>/slot1`
- **THEN** the page at `/systems/distributed/hotel1.slot1` opens

#### Scenario: Channel in both systems of a node
- **WHEN** node A's `potentiostat_channel1` is in its own system `potentiostats` and, through `slot1`, in the assembled `hotel1`, and the user opens `/systems/<node A>/potentiostat_channel1`
- **THEN** the view of node A's `potentiostat_channel1` opens

#### Scenario: Second node joins while a part is open
- **WHEN** the page of node A's `hotel1` is open, with a setpoint typed, and node B starts contributing to `hotel1`
- **THEN** the page stays with the typed setpoint, and shows a link to the assembled `hotel1`

### Requirement: Each role is served by its own node
In the live view of a distributed system, values, plots, trends and acquisition data of a role SHALL come from the node providing its module, and writes and commands SHALL be sent to that node only.

#### Scenario: Write to one of two nodes
- **WHEN** nodes A and B both have a module `controller`, B's plays role `slot1.temperature`, and the user sets the `target` of that role
- **THEN** the change is sent to node B, and nothing is sent to node A

#### Scenario: Recording gap on one node
- **WHEN** recording of node B stops while node A goes on
- **THEN** only the plots of node B's roles break their lines

### Requirement: Nothing meant for a node goes to another
A write or command SHALL be sent only to the session of the node that the page showed for the role when the user entered it. When another node, or another session of the same node, provides the role by then, it SHALL be refused, and the text typed for the one before SHALL be gone. A write still waiting to be sent SHALL not be sent once its node is no longer part of the system. A control of a view's own that does not say which session it is for SHALL be refused, except for the command `stop`.

#### Scenario: Another node takes the place while a setpoint is typed
- **WHEN** a setpoint is typed for `heater` of node A, node C takes A's place, and the browser still sends the form of A
- **THEN** nothing is sent to C, and C's field is empty

#### Scenario: A stop button of the view's own
- **WHEN** a body has a button for `stop` that names only the role and the command
- **THEN** the command goes to the node that provides the role

### Requirement: The live view follows its nodes
The live view of a distributed system SHALL update without a reload when a node joins, leaves, connects, disconnects or changes its description. Typed text and pending writes for roles of the other nodes SHALL be kept, also while the view cannot open. A node that is slow to answer SHALL hold up neither the page nor the values of the others, and its values SHALL appear once it answers.

#### Scenario: Node joins while the user types
- **WHEN** the user has typed a setpoint for a role of node A, and node B joins the system
- **THEN** node B's roles appear, and the typed setpoint is still there
