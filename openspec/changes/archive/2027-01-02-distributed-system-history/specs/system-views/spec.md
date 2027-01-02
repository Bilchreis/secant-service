# Spec Delta

## MODIFIED Requirements

### Requirement: Links into views
The node header's list of systems, on the dashboard and in the data browser, SHALL link each entry that has a view to its live view (dashboard) or historical view (data browser). On the dashboard, an entry that is only in a part of an assembled system SHALL link to the live view in the assembled one. The live view SHALL link to the historical view of the same system in the running session. The live view of a distributed system SHALL link to the historical view of that system (`distributed-system-history`).

#### Scenario: From the dashboard
- **WHEN** the dashboard's node header lists `mag5t_x`, which has a view
- **THEN** `mag5t_x` links to `/systems/<host:port>/mag5t_x`

#### Scenario: From the live view into history
- **WHEN** the live view of `mag5t_x` is open
- **THEN** it links to `/browse/node/<session uuid>/systems/mag5t_x`

#### Scenario: Live view of a distributed system
- **WHEN** the live view of the distributed system `hotel1` is open
- **THEN** it links to `/distributed/hotel1/history`, and to its nodes' dashboards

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
