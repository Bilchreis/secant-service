# Spec Delta

## MODIFIED Requirements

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
