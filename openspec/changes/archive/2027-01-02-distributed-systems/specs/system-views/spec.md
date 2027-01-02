# Spec Delta

## ADDED Requirements

### Requirement: The dashboard leads to a node's own and its distributed systems
The dashboard's node header SHALL lead to the system views with one part for the top-level systems of the node's own, and one part for each distributed system the node contributes to, named after its root. Each part SHALL open its view directly, except that several own systems with a view share a menu. A part without a view SHALL NOT be shown. The parts SHALL follow the nodes without a reload.

#### Scenario: Own system and hotel
- **WHEN** the temperature node declares its own `temperature_control` and contributes to the distributed `HZB_sotex_hotel1`, both with a view
- **THEN** the header has one part that opens `temperature_control` on that node, and one named `HZB_sotex_hotel1` that opens the assembled hotel with all its nodes

#### Scenario: No system of its own
- **WHEN** the potentiostat node declares nothing but its part of `HZB_sotex_hotel1`
- **THEN** the header has only the part for `HZB_sotex_hotel1`

#### Scenario: Two distributed systems
- **WHEN** a gas supply node contributes to `hotel1` and `hotel2`
- **THEN** the header has a part for each

#### Scenario: Only the node's own systems
- **WHEN** a node contributes to no distributed system
- **THEN** the header has the one button or menu it had before

#### Scenario: Another node joins
- **WHEN** the dashboard of node A is open, `hotel1` is on node A only, and node B starts contributing to it
- **THEN** `hotel1` moves from the node's own systems to a part of its own

### Requirement: The header names missing parts
The header of a system view SHALL say how many of its parts are marked as missing, and which. This SHALL go away without a reload once they are there. Absent optional parts SHALL NOT be counted.

#### Scenario: Two parts missing
- **WHEN** the live view of `slot1` is open and its expected temperature sensor and temperature controller are absent
- **THEN** the header says that 2 parts are missing and names both roles

#### Scenario: The node connects
- **WHEN** the temperature node connects for the first time
- **THEN** both parts show their values, and the header no longer says that parts are missing

### Requirement: A view that cannot open names what it needs
When a definition gives a view for a system but the system does not match because required roles or their parameters are absent, the page at the system's address SHALL name them. In a distributed system it SHALL also show the contributing and the missing nodes. The page SHALL open the view without a reload once the system matches.

#### Scenario: Slot without its potentiostat
- **WHEN** the user opens `slot1`, whose view requires `potentiostat.queue`, while only the temperature node is connected
- **THEN** the page says that the view needs `potentiostat.queue`, which no connected node provides

#### Scenario: Potentiostat node connects
- **WHEN** that page is open and the potentiostat node connects
- **THEN** the view of `slot1` opens

#### Scenario: No view for the system
- **WHEN** no definition gives a view for the system's name and version
- **THEN** the page says that there is no view, as before
### Requirement: A body can link to its subsystems
A view body and its components SHALL be able to get the address of the view of the subsystem in a role path, without reading the database. The address SHALL lead to the live view in a live view, and in a historical view to the historical view of the same session. A role that leads to no subsystem, or to one without a view, SHALL have no address.

#### Scenario: Slot cards of a hotel
- **WHEN** the live view of the distributed system `hotel1` is open and `slot1` has a view
- **THEN** the body can link its `slot1` card to `/systems/distributed/hotel1.slot1`

#### Scenario: System of one node
- **WHEN** node `localhost:10800` maps role `X` of `mag5t` to `mag5t_x`, which has a view, and the live view of `mag5t` is open
- **THEN** the body gets `/systems/localhost:10800/mag5t_x` for role `X`

#### Scenario: Historical view
- **WHEN** the historical view of `mag5t` of a session is open
- **THEN** the body gets `/browse/node/<uuid>/systems/mag5t_x` for role `X`

#### Scenario: Role of a module
- **WHEN** the body asks for the address of a role that a module plays
- **THEN** it gets none, and the view renders

## MODIFIED Requirements

### Requirement: A view of a system definition
A system definition MAY give one view per version it handles. A view SHALL name the roles it reads, with the parameters it reads from each, split into required, expected and optional ones, MAY name the commands it runs per role, and SHALL give a body. A required role is one the view cannot do without; an expected one belongs to a complete system, but the view works without it. A definition without a view, or whose view names no expected roles, SHALL work as before.

#### Scenario: Definition without a view
- **WHEN** a `PowerSupply` system definition handles version 0 with cards and gives no view
- **THEN** its cards and plots are used as before, and a `PowerSupply:0` system is listed on the Systems page without a view

#### Scenario: Expected role absent
- **WHEN** the `BatteryHotelSlot` view requires `potentiostat.queue` and expects `temperature.temperature`, and `slot1` has only the potentiostat because the temperature node has never connected
- **THEN** `slot1` matches the view, which opens with `temperature.temperature` marked as missing

#### Scenario: Required role absent
- **WHEN** the same view is matched to a `slot1` that has only the temperature sensor
- **THEN** `slot1` does not match the view

#### Scenario: Role named twice
- **WHEN** a view that is put together from parts names one role as expected in one part and as optional in another
- **THEN** the role is expected; required would win over both
### Requirement: The Systems page
The service SHALL have a Systems page, reached from the main navigation. It SHALL have a section per equipment id, listing every `systems` entry of one of its nodes with running services: its local name, system reference, description and node, whether it is a subsystem of another entry, and whether it has a view. A distributed system SHALL be listed once, with its contributing nodes, its subsystems and any reasons why its parts do not fit together, and the parts of an assembled one SHALL NOT be listed with their nodes, nor at addresses these had before. An entry with a view SHALL link to its live view. Subsystems SHALL be collapsed under the entries containing them until those are expanded.

#### Scenario: Two nodes with systems
- **WHEN** node A declares `mag5t` and `mag5t_x`, and node B declares `gas1`
- **THEN** the page lists all three with their nodes, and `mag5t_x` is shown as part of `mag5t`

#### Scenario: No systems
- **WHEN** no connected node declares systems
- **THEN** the page says so and links to the dashboard

#### Scenario: Subsystems collapsed
- **WHEN** the page opens and `mag5t` contains `mag5t_x`
- **THEN** `mag5t` is shown with its number of subsystems and `mag5t_x` is hidden, until the user expands `mag5t`; the systems expanded stay expanded while the page updates

#### Scenario: Several nodes of one equipment id
- **WHEN** 27 nodes with equipment id `sim_reactor_cell` declare `reactor`
- **THEN** the page has one section for `sim_reactor_cell` that lists `reactor` once

#### Scenario: Distributed system
- **WHEN** nodes A and B both contribute to `hotel1`, and node A also declares `gas1`
- **THEN** the page lists `hotel1` once with both nodes, and `gas1` with node A

#### Scenario: Address a contributor has left
- **WHEN** node A contributes to `hotel1` and is also listed, disconnected, at the address it had before
- **THEN** its part of `hotel1` is listed for neither address

#### Scenario: Parts that do not fit together
- **WHEN** nodes A and B both provide the same role of `hotel1`
- **THEN** the page lists `hotel1` with the reason, and also each node's own `hotel1` with its node

### Requirement: The live view follows the node
When the node's description changes, the live view SHALL match the system again against the new description, keeping the page open. When the node disconnects, the view SHALL show it disconnected and keep the last values, each marked as the last value of a disconnected node. When the system no longer matches a view, the page SHALL say so.

#### Scenario: Node reconnects with a new description
- **WHEN** the node restarts with a description in which `mag5t_x` still matches
- **THEN** the view shows the new session's values without a reload

#### Scenario: Node disconnects
- **WHEN** the node disconnects
- **THEN** the view stays, marked disconnected, with the last values marked as such, and its writes are disabled

### Requirement: Links into views
The node header's list of systems, on the dashboard and in the data browser, SHALL link each entry that has a view to its live view (dashboard) or historical view (data browser). On the dashboard, an entry that is only in a part of an assembled system SHALL link to the live view in the assembled one. The live view SHALL link to the historical view of the same system in the running session. The live view of a distributed system SHALL have no such link, since a session belongs to one node.

#### Scenario: From the dashboard
- **WHEN** the dashboard's node header lists `mag5t_x`, which has a view
- **THEN** `mag5t_x` links to `/systems/<host:port>/mag5t_x`

#### Scenario: From the live view into history
- **WHEN** the live view of `mag5t_x` is open
- **THEN** it links to `/browse/node/<session uuid>/systems/mag5t_x`

#### Scenario: Live view of a distributed system
- **WHEN** the live view of the distributed system `hotel1` is open
- **THEN** it has no link to a historical view, and links to its nodes' dashboards
