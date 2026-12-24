# Spec Delta

## ADDED Requirements

### Requirement: Distributed systems are remembered
Once two nodes have contributed to a system whose parts fit together, the service SHALL remember it by its root name, with each node that belongs to it and the roles that node provided, also across restarts. It SHALL stay a distributed system until it is forgotten, whatever number of its nodes is there. Parts that do not fit together SHALL neither add to nor change what is remembered.

#### Scenario: Restart with one node off
- **WHEN** `HZB_sotex_hotel1` is remembered with three nodes, and the service restarts while the temperature node is off
- **THEN** it is a distributed system at the same address, with two contributing nodes, and names the temperature node as missing

#### Scenario: One node left
- **WHEN** only the potentiostat node of the three is there
- **THEN** `HZB_sotex_hotel1` is still a distributed system, and not one of the potentiostat node's own

#### Scenario: A conflict for a while
- **WHEN** `hotel1` is remembered with nodes A and B, and node C appears with a role that A also provides, and goes again
- **THEN** `hotel1` consists of A and B all the time, and C never belongs to it

#### Scenario: System of one node
- **WHEN** `gas_dosing` has only ever been declared by one node
- **THEN** it is not remembered

### Requirement: An absent node keeps its roles
A role of a node that is disconnected or missing SHALL stay that node's until the node returns without it or is forgotten. When another node provides such a role, the system SHALL be in conflict, as with two running nodes.

#### Scenario: Pressure node of another rig
- **WHEN** `SOTEX_pressure` of `hotel1` is off, whether or not the service was restarted since, and `RIG2_pressure` starts with the same role of a system with the same name
- **THEN** `RIG2_pressure` does not become part of `hotel1`, whose page says that it provides a role of the absent `SOTEX_pressure`

#### Scenario: Node replaced
- **WHEN** `RIG2_pressure` is the replacement, and the user forgets `SOTEX_pressure` on that page
- **THEN** `RIG2_pressure` becomes part of `hotel1`, and the conflict is over

### Requirement: A system in conflict is locked
While a system is in conflict, the live views of the system, of its subsystems and of every node's part of it SHALL NOT send any write or command except `stop`, and SHALL show their controls as locked. This SHALL also hold for what was entered before and not sent yet. The lock SHALL end without a reload once the conflict is over, with typed text kept.

#### Scenario: Setpoint while two nodes claim one role
- **WHEN** nodes A and C both provide `slot1.temperature` of `hotel1`, and the user tries to set the pressure of `slot1`, which only node B provides
- **THEN** nothing is sent, and the control says that the system is locked because of a conflict

#### Scenario: Stop during a conflict
- **WHEN** a measurement runs on node A when the conflict begins, and the user presses stop
- **THEN** `stop` is sent to node A

#### Scenario: Conflict resolved
- **WHEN** the user has typed a setpoint, the view is locked, and node C is switched off
- **THEN** the controls work again without a reload, and the typed setpoint is still there

#### Scenario: Dashboard of a node
- **WHEN** `hotel1` is locked, and the user opens the dashboard of node B
- **THEN** its modules can be operated there

### Requirement: A conflict is explained where the user works
Every live view that is locked SHALL show a warning at its top that stays in view and cannot be dismissed. It SHALL name each role provided twice with the nodes providing it, or the differing system types or versions, SHALL say which of the nodes belong to the system if that is known, and SHALL say what ends the conflict.

#### Scenario: Role provided twice
- **WHEN** `slot1` of `hotel1` is open, and node C starts with the role `slot1.temperature` that belongs to `SOTEX_temperature`
- **THEN** a warning appears without a reload, naming the role, C as the node that does not belong, and `SOTEX_temperature`, and says to switch off or rename one of them

#### Scenario: Different versions
- **WHEN** node C starts with `hotel1` as `BatteryHotel:1`, while the hotel is `BatteryHotel:0`
- **THEN** the warning names both versions and the nodes declaring them

### Requirement: An absent node can be forgotten
A user SHALL be able to forget a node of a distributed system that is disconnected or missing, after confirming it. The node SHALL then no longer belong to the system, and its parts SHALL be as if it had never been there, until it connects again with its part. Forgetting SHALL be refused while the node is connected. Recorded sessions SHALL be kept.

#### Scenario: Retired node
- **WHEN** the pressure node was replaced by one with another equipment id, and the user forgets the old one
- **THEN** the system no longer names it, on every open page, and the old node's sessions are still in the data browser

#### Scenario: Node returns while the user confirms
- **WHEN** the user confirms forgetting a node that has connected again in the meantime
- **THEN** nothing is forgotten, and the page says why

#### Scenario: Forgotten node returns
- **WHEN** a forgotten node connects again and still declares its part
- **THEN** it belongs to it again

### Requirement: A distributed system can be forgotten
A user SHALL be able to forget a distributed system of which at most one node is connected, after confirming it. If one node still declares it, it SHALL then be a system of that node. Recorded sessions SHALL be kept. With two or more connected nodes, forgetting SHALL be refused.

#### Scenario: Setup taken apart
- **WHEN** none of the nodes of `hotel1` is running, and the user forgets `hotel1`
- **THEN** it is no longer listed, and its address says that there is no such system

#### Scenario: Name shared by accident
- **WHEN** nodes A and B both declared `test1` once, B now has another name for its system, and the user forgets `test1`
- **THEN** `test1` is a system of node A, at node A's address

### Requirement: The database does not hold up distributed systems
Assembling, the live views and writing to nodes SHALL work while the database is slow or unavailable. What could not be stored SHALL be stored once the database is back. Forgetting SHALL fail with a message, and forget nothing, when it cannot be stored.

#### Scenario: Node joins during an outage
- **WHEN** the database is unavailable, node B starts contributing to `hotel1`, and the database returns
- **THEN** the live view shows B's parts at once, and B is still known as part of `hotel1` after a restart of the service

#### Scenario: Service starts before the database answers
- **WHEN** the service starts with nodes A and B contributing to `hotel1`, and the records can only be read a minute later
- **THEN** `hotel1` is assembled from A and B at once, and the missing node C is named when the records have been read

### Requirement: The sessions of a distributed system are recorded
The service SHALL record each session that contributed to a distributed system, and since when. A session that is deleted SHALL disappear from that record without affecting which nodes belong to the system.

#### Scenario: Node with a new description
- **WHEN** the temperature node of `hotel1` restarts with a changed description and so begins a new session
- **THEN** both sessions are recorded as sessions of `hotel1`

#### Scenario: Old session purged
- **WHEN** the only session of the missing pressure node is deleted from the data browser and purged
- **THEN** `hotel1` still names the pressure node as missing

## MODIFIED Requirements

### Requirement: Parts that do not fit together
Parts SHALL NOT be assembled when the nodes give one system different system names or versions, when two nodes provide a module for one role, when a role is a module on one node and a subsystem on another, when a role names nothing on its node, when a system contains itself, or when a root or role name is not usable in a path. The system is then *in conflict*. If it is remembered and the parts of the nodes that belong to it fit together, it SHALL stay assembled from those alone, and the other nodes' parts SHALL stay systems of their nodes. Otherwise each node's part SHALL stay a system of its node. A node that does not belong to the system and is disconnected SHALL NOT cause a conflict.

#### Scenario: Role provided twice
- **WHEN** nodes A and B both map role `temperature` of `hotel1.slot1` to a module
- **THEN** `hotel1` is not assembled, and the reason names the role, both nodes and both modules

#### Scenario: Two complete systems with one name
- **WHEN** two unrelated nodes each declare a complete `cryo1` (`Cryostat:0`)
- **THEN** both stay systems of their nodes with their views, which are locked, and the Systems page says that `cryo1` is provided twice

#### Scenario: Different versions
- **WHEN** node A declares `hotel1` as `BatteryHotel:0` and node B as `BatteryHotel:1`
- **THEN** `hotel1` is not assembled, and the reason names both versions

#### Scenario: Copy of a working hotel is switched on
- **WHEN** `hotel1` is remembered with nodes A and B, both running, and node C starts with a role of `hotel1` that A also provides
- **THEN** `hotel1` stays assembled from A and B with their values, C's part is a system of C, and both are locked

#### Scenario: The copy is switched off
- **WHEN** node C is switched off during that conflict, and the service keeps trying to reach it
- **THEN** the conflict is over

#### Scenario: Node of the system changes its version
- **WHEN** node B, which belongs to `hotel1`, returns with `BatteryHotel:1` while node A still declares `BatteryHotel:0`
- **THEN** `hotel1` is not assembled, its page gives the reason and the nodes, and each node's part is locked

### Requirement: Missing nodes are reported
A node that belongs to a distributed system and has no running services SHALL be shown as missing, with the time it was last there if that is known. It SHALL no longer be shown as missing when it returns, with or without its part; without it, it SHALL no longer belong to the system. With no node left, the system SHALL still be listed on the Systems page, and its page SHALL name the missing nodes.

#### Scenario: Node leaves and returns
- **WHEN** the services of the temperature node stop, and later start again with the same part
- **THEN** `hotel1` shows that node as missing in between, at the same address, and as contributing afterwards

#### Scenario: Node returns without its part
- **WHEN** the temperature node returns with a description that has no `hotel1`
- **THEN** the node is neither contributing nor missing

#### Scenario: After a restart of the service
- **WHEN** the service restarts while the temperature node is off
- **THEN** `hotel1` names the temperature node as missing, and the roles it provided are marked with its name

#### Scenario: All nodes off
- **WHEN** no node of `hotel1` has running services, and the user opens its address
- **THEN** the page names all its nodes as missing, and opens the view by itself once enough of them return

### Requirement: Names that differ only in case
Roots of different nodes whose names differ only in letter case SHALL NOT be assembled and SHALL be reported on the Systems page. A remembered system SHALL stay assembled from its nodes meanwhile, and is not in conflict. Role names within one system that differ only in letter case SHALL count as parts that do not fit together.

#### Scenario: Misspelt root
- **WHEN** node A declares the root `Hotel1` and node B the root `hotel1`
- **THEN** both stay systems of their nodes, and the Systems page says that the names differ only in letter case

#### Scenario: Misspelt root beside a working system
- **WHEN** `hotel1` is assembled from nodes A and B, and node C starts with the root `Hotel1`
- **THEN** `hotel1` stays assembled and can be operated, and the Systems page says that the names differ only in letter case

### Requirement: Live view of a distributed system
A distributed system and each of its subsystems SHALL be matched to views as systems of one node are, and SHALL open in a live view addressed by the root name and the roles leading to it, independent of any node's address: `/distributed/<root>` and `/distributed/<root>.<role>`. The view SHALL render the same body a system of one node would get.

#### Scenario: Slot view over three nodes
- **WHEN** the potentiostat, temperature and pressure nodes contribute to `HZB_sotex_hotel1`, and the user opens its `slot1`
- **THEN** the page at `/distributed/HZB_sotex_hotel1.slot1` shows the `BatteryHotelSlot` view with current values from all three nodes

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
- **THEN** the page at `/distributed/hotel1` opens

#### Scenario: Subsystem of the part
- **WHEN** node A's entry `slot1` is only in role `slot1` of its `hotel1`, and the user opens `/systems/<node A>/slot1`
- **THEN** the page at `/distributed/hotel1.slot1` opens

#### Scenario: Channel in both systems of a node
- **WHEN** node A's `potentiostat_channel1` is in its own system `potentiostats` and, through `slot1`, in the assembled `hotel1`, and the user opens `/systems/<node A>/potentiostat_channel1`
- **THEN** the view of node A's `potentiostat_channel1` opens

#### Scenario: Second node joins while a part is open
- **WHEN** the page of node A's `hotel1` is open, with a setpoint typed, and node B starts contributing to `hotel1`
- **THEN** the page stays with the typed setpoint, and shows a link to the assembled `hotel1`
