# system-views Specification

## Purpose

Lets a SECoP system (RFC-104) be seen and operated as a whole: a system definition gives a tailored view for the system, and the service lists every system of the connected nodes, opens a live view of a matched system, and links to it from the node pages.

## Requirements

### Requirement: A view of a system definition
A system definition MAY give one view per version it handles. A view SHALL name the roles it reads, with the parameters it reads from each, split into required, expected and optional ones, MAY name the commands it runs per role, and SHALL give either a body or pages (`system-view-pages`). A required role is one the view cannot do without; an expected one belongs to a complete system, but the view works without it. A definition without a view, or whose view names no expected roles, SHALL work as before.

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

#### Scenario: Neither or both
- **WHEN** a definition in the definitions directory gives a view with neither a body nor pages, or with both
- **THEN** the load is refused with a message that names the definition, and the definitions in use stay

### Requirement: Roles inside subsystems
A view's role SHALL be either a role of the system itself or a path of roles into its subsystems, written with dots (`X.current` is role `current` of the subsystem in role `X`). A path SHALL resolve through the node's `systems` entries the same way bindings do, and two roles leading to the same subsystem SHALL both resolve.

#### Scenario: Role of a subsystem
- **WHEN** `mag5t` (`VectorMagnet:0`) maps role `X` to `mag5t_x` (`PowerSupply:0`), which maps `current` to `magcur_x`, and the `VectorMagnet` view reads `X.current`
- **THEN** the view reads `magcur_x` for `X.current`

#### Scenario: Path through a module
- **WHEN** a view reads `X.current` and role `X` of the system names a module instead of a subsystem
- **THEN** `X.current` is missing

#### Scenario: Two roles to one subsystem
- **WHEN** roles `X` and `main` of `mag5t` both name `mag5t_x`, and the view reads `X.current` and `main.current`
- **THEN** both resolve to `magcur_x`

### Requirement: Matching a system to a view
A `systems` entry of a node SHALL match a view when a system definition in use has the entry's system name, handles its version, gives a view for that version, and every required role resolves to a module that has every required parameter. Subsystems SHALL be matched as entries of their own. The first matching definition in the order of `system-module-cards` SHALL be used.

#### Scenario: Matching system
- **WHEN** a `PowerSupply` view for version 0 requires role `current` with `value` and `target`, and `mag5t_x` (`PowerSupply:0`) maps `current` to `magcur_x`, which has both
- **THEN** `mag5t_x` matches that view

#### Scenario: Required parameter missing
- **WHEN** `magcur_x` has no `target`
- **THEN** `mag5t_x` has no view and the Systems page still lists it

#### Scenario: Optional role missing
- **WHEN** the view reads optional role `power` and `mag5t_x` maps no `power`
- **THEN** `mag5t_x` matches, and the view shows `power` as missing

#### Scenario: Subsystem with its own view
- **WHEN** `mag5t` (`VectorMagnet:0`) has no view, and its subsystem `mag5t_x` (`PowerSupply:0`) matches the `PowerSupply` view
- **THEN** `mag5t_x` opens with the `PowerSupply` view and `mag5t` has none

### Requirement: Matching never fails
Matching SHALL never fail, whatever the node declares. A view whose definition raises while matching SHALL be treated as not matching.

#### Scenario: Malformed systems
- **WHEN** a node's `systems` property is not an object
- **THEN** the node has no systems on the Systems page and the page renders

#### Scenario: Cycle
- **WHEN** entry `a` maps role `inner` to `b`, entry `b` maps role `outer` to `a`, and a view reads `inner.outer.inner.x`
- **THEN** matching ends and the path is missing

### Requirement: The Systems page
The service SHALL have a Systems page, reached from the main navigation. It SHALL have a section per equipment id, listing every `systems` entry of one of its nodes with running services: its local name, system reference, description and node, whether it is a subsystem of another entry, and whether it has a view. A distributed system SHALL be listed once, with its contributing nodes, its subsystems and any reasons why its parts do not fit together, and the parts of an assembled one SHALL NOT be listed with their nodes, nor at addresses these had before. A distributed system without a contributing node and without a conflict SHALL NOT be listed; it is found among the recordings (`system-recordings`). An entry with a view SHALL link to its live view. Subsystems SHALL be collapsed under the entries containing them until those are expanded.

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

#### Scenario: Distributed system that is off
- **WHEN** `hotel2` is remembered with two nodes, and neither has running services, nor does any other node that declares it
- **THEN** the page does not list `hotel2`, and leads to the list of recorded systems

#### Scenario: Own nodes gone, claimed by another
- **WHEN** neither node of `hotel2` has running services, and the connected node C, which does not belong to it, declares a role that one of them provided
- **THEN** `hotel2` is listed with the conflict

#### Scenario: Connection lost
- **WHEN** all nodes of `hotel1` lose their connection and none is closed
- **THEN** `hotel1` stays on the page, with its nodes marked as disconnected

### Requirement: The Systems page follows the nodes
The Systems page SHALL update without a reload when a node's services start or stop, when a node's description changes, when a node connects, disconnects or is closed, and after a successful load of the system definitions.

#### Scenario: Node connects
- **WHEN** the Systems page is open and a node declaring `gas1` gets its services started
- **THEN** `gas1` appears on the page

#### Scenario: View added in the directory
- **WHEN** the Systems page is open and a definition giving a view for `GasManifold:0` is added to the definitions directory
- **THEN** after the load, `gas1` links to its live view

#### Scenario: Node closed
- **WHEN** the Systems page is open and the only node with equipment id `lab_a` is closed
- **THEN** its section goes away

### Requirement: The live view
A matched system SHALL open in a live view addressed by its node's `host:port` and its local name. The view SHALL render the view's body with the current values of every parameter the view reads, and SHALL show the system's name, reference, description, node and connection state.

#### Scenario: Opening a live view
- **WHEN** the user opens `mag5t_x` on node `localhost:10800` from the Systems page
- **THEN** the page at `/systems/localhost:10800/mag5t_x` shows the `PowerSupply` view's body with the current values of `magcur_x`

#### Scenario: Unknown system
- **WHEN** the address names a node that is not connected, or a local name the node does not declare, or an entry without a view
- **THEN** the page says so and links to the Systems page

#### Scenario: Services still starting
- **WHEN** the live view is opened while the node's services are still starting
- **THEN** the page says the node is starting, and shows the view once its services are ready

### Requirement: Live values in the view
The live view SHALL update every value it shows as the node reports it, at the rate the dashboard updates, for every parameter the view reads and only for those—including throttled timestamp-only refreshes when a reading's value is unchanged so live freshness stays current. A value the node reports as an error SHALL be shown as that error.

#### Scenario: Value changes
- **WHEN** `magcur_x`'s `value` changes on the node
- **THEN** the live view shows the new value within the dashboard's update interval

#### Scenario: Timestamp-only refresh for a read parameter
- **WHEN** `magcur_x`'s `value` is unchanged but arrives with a newer `t` timestamp after the throttle cadence
- **THEN** the live view updates that parameter's stored timestamp so its widgets remain fresh

#### Scenario: Parameter not read
- **WHEN** a parameter of `magcur_x` that the view does not read changes (other than a role module's `pollinterval` tracked for staleness thresholds)
- **THEN** the view does not re-render for it

### Requirement: Role module poll intervals are tracked for staleness
A live system view SHALL supply each matched role module's current `pollinterval` (when the module has a positive `pollinterval` parameter) to its widgets for staleness threshold calculation, and update it when `pollinterval` changes, without requiring the system view definition to declare `pollinterval` in `reads`.

#### Scenario: View reads value without declaring pollinterval
- **WHEN** a system view declares only `value` for role `current` and the bound module `magcur_x` has `pollinterval` set to `2` seconds
- **THEN** the live view makes `magcur_x`'s `pollinterval` available to its widgets so `current:value` uses a 20-second staleness threshold

#### Scenario: Role module pollinterval changes live
- **WHEN** `magcur_x`'s `pollinterval` changes from `2` seconds to `5` seconds while the live system view is open
- **THEN** the view updates that role's tracked `pollinterval` so widgets use a 50-second staleness threshold

### Requirement: The live view follows the node
When the node's description changes, the live view SHALL match the system again against the new description, keeping the page open. When the node disconnects, the view SHALL show it disconnected and keep the last values, each marked as the last value of a disconnected node. When the system no longer matches a view, the page SHALL say so.

#### Scenario: Node reconnects with a new description
- **WHEN** the node restarts with a description in which `mag5t_x` still matches
- **THEN** the view shows the new session's values without a reload

#### Scenario: Node disconnects
- **WHEN** the node disconnects
- **THEN** the view stays, marked disconnected, with the last values marked as such, and its writes are disabled

### Requirement: The live view follows a definitions load
After a successful load of the system definitions, an open live view SHALL match its system again and render with the new definitions, keeping the system open.

#### Scenario: View body changed
- **WHEN** the body of the `PowerSupply` view is changed in the definitions directory
- **THEN** the open live view of `mag5t_x` shows the new body after the load

### Requirement: Links into views
The node header's list of systems, on the dashboard and on the session page, SHALL link each entry that has a view to its live view (dashboard) or historical view (session page). On the dashboard, an entry that is only in a part of an assembled system SHALL link to the live view in the assembled one. The live view SHALL link to the historical view of the same system in the running session. The live view of a distributed system SHALL link to the historical view of that system (`distributed-system-history`).

#### Scenario: From the dashboard
- **WHEN** the dashboard's node header lists `mag5t_x`, which has a view
- **THEN** `mag5t_x` links to `/systems/<host:port>/mag5t_x`

#### Scenario: From the live view into history
- **WHEN** the live view of `mag5t_x` is open
- **THEN** it links to `/browse/node/<session uuid>/systems/mag5t_x`

#### Scenario: Live view of a distributed system
- **WHEN** the live view of the distributed system `hotel1` is open
- **THEN** it links to `/distributed/hotel1/history`, and to its nodes' dashboards

### Requirement: A failing view body
A view body that raises SHALL NOT affect the dashboard, the Systems page, recording or other systems' views.

#### Scenario: Body raises
- **WHEN** the `PowerSupply` view's body raises on a value
- **THEN** only that view's page fails, and the dashboard of the same node keeps working

### Requirement: Views with state of their own
A view body SHALL be able to render a LiveView component defined in the definitions directory, in the live view and in the historical view alike. The component SHALL keep its state while the view's values update, and SHALL start anew when the page loads again, including after a definitions load.

#### Scenario: State survives value updates
- **WHEN** a view's component has recorded a user's choice and a parameter the view reads changes
- **THEN** the component still shows that choice, with the new value

#### Scenario: A definitions load
- **WHEN** the definitions directory is loaded again while a page with such a component is open
- **THEN** the page shows the view of the new definitions, with the component in its initial state

#### Scenario: The component raises
- **WHEN** a view's component raises while handling an event
- **THEN** only that view's page fails, as for a body that raises

### Requirement: Sections of nodes without an equipment id
On the Systems page, a node without an equipment id SHALL have a section of its own.

#### Scenario: Two nodes without an equipment id
- **WHEN** two nodes without an equipment id declare systems
- **THEN** the page has a section for each, named by its address

### Requirement: Node of a section
A section of the Systems page SHALL show the systems of the first online node in address order, or with none online of the node that disconnected last, until the user chooses another. It SHALL show that node's address and connection state. A section with several nodes SHALL have a dropdown to choose one, in the order and with the labels of the dashboard's dropdown. A chosen node SHALL stay chosen while the page is open and the node is listed.

#### Scenario: Online node first
- **WHEN** `sim_reactor_cell` has one online node and 26 disconnected ones and the page opens
- **THEN** the section shows the systems and the address of the online node

#### Scenario: Another node chosen
- **WHEN** the user chooses a disconnected node whose description declares `reactor` and `heater`, while the online one declares only `reactor`
- **THEN** the section lists `reactor` and `heater`, their links lead to the chosen node, and it stays chosen when another node connects

#### Scenario: Chosen node closed
- **WHEN** the chosen node is closed
- **THEN** the section shows the node it would show without a choice

#### Scenario: Expanded systems
- **WHEN** the user has expanded `mag5t` and chooses another node of the section that also declares `mag5t`
- **THEN** `mag5t` is still expanded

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
A view body and its components SHALL be able to get the address of the view of the subsystem in a role path, without reading the database. The address SHALL lead to the live view in a live view, and in a historical view to the historical view of the same session, or of the same distributed system. A role that leads to no subsystem, or to one without a view, SHALL have no address.

#### Scenario: Slot cards of a hotel
- **WHEN** the live view of the distributed system `hotel1` is open and `slot1` has a view
- **THEN** the body can link its `slot1` card to `/distributed/hotel1.slot1`

#### Scenario: System of one node
- **WHEN** node `localhost:10800` maps role `X` of `mag5t` to `mag5t_x`, which has a view, and the live view of `mag5t` is open
- **THEN** the body gets `/systems/localhost:10800/mag5t_x` for role `X`

#### Scenario: Historical view
- **WHEN** the historical view of `mag5t` of a session is open
- **THEN** the body gets `/browse/node/<uuid>/systems/mag5t_x` for role `X`

#### Scenario: Historical view of a distributed system
- **WHEN** the historical view of `hotel1` is open and `slot1` has a view
- **THEN** the body gets `/distributed/hotel1.slot1/history` for role `slot1`

#### Scenario: Role of a module
- **WHEN** the body asks for the address of a role that a module plays
- **THEN** it gets none, and the view renders
