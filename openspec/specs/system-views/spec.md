# system-views Specification

## Purpose

Lets a SECoP system (RFC-104) be seen and operated as a whole: a system definition gives a tailored view for the system, and the service lists every system of the connected nodes, opens a live view of a matched system, and links to it from the node pages.

## Requirements

### Requirement: A view of a system definition
A system definition MAY give one view per version it handles. A view SHALL name the roles it reads, with the parameters it reads from each, split into required and optional ones, MAY name the commands it runs per role, and SHALL give a body. A definition without a view SHALL work as before.

#### Scenario: Definition without a view
- **WHEN** a `PowerSupply` system definition handles version 0 with cards and gives no view
- **THEN** its cards and plots are used as before, and a `PowerSupply:0` system is listed on the Systems page without a view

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
The service SHALL have a Systems page, reached from the main navigation. It SHALL list every `systems` entry of every node that has running services: its local name, system reference, description and node, whether it is a subsystem of another entry, and whether it has a view. An entry with a view SHALL link to its live view. Subsystems SHALL be collapsed under the entries containing them until those are expanded.

#### Scenario: Two nodes with systems
- **WHEN** node A declares `mag5t` and `mag5t_x`, and node B declares `gas1`
- **THEN** the page lists all three with their nodes, and `mag5t_x` is shown as part of `mag5t`

#### Scenario: No systems
- **WHEN** no connected node declares systems
- **THEN** the page says so and links to the dashboard

#### Scenario: Subsystems collapsed
- **WHEN** the page opens and `mag5t` contains `mag5t_x`
- **THEN** `mag5t` is shown with its number of subsystems and `mag5t_x` is hidden, until the user expands `mag5t`; the systems expanded stay expanded while the page updates

### Requirement: The Systems page follows the nodes
The Systems page SHALL update without a reload when a node's services start or stop, when a node's description changes, and after a successful load of the system definitions.

#### Scenario: Node connects
- **WHEN** the Systems page is open and a node declaring `gas1` gets its services started
- **THEN** `gas1` appears on the page

#### Scenario: View added in the directory
- **WHEN** the Systems page is open and a definition giving a view for `GasManifold:0` is added to the definitions directory
- **THEN** after the load, `gas1` links to its live view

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
The node header's list of systems, on the dashboard and in the data browser, SHALL link each entry that has a view to its live view (dashboard) or historical view (data browser). The live view SHALL link to the historical view of the same system in the running session.

#### Scenario: From the dashboard
- **WHEN** the dashboard's node header lists `mag5t_x`, which has a view
- **THEN** `mag5t_x` links to `/systems/<host:port>/mag5t_x`

#### Scenario: From the live view into history
- **WHEN** the live view of `mag5t_x` is open
- **THEN** it links to `/browse/node/<session uuid>/systems/mag5t_x`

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
