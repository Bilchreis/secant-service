# Spec Delta

## MODIFIED Requirements

### Requirement: Parts whose node has left are marked as missing
A role that a node belonging to the distributed system provided, and that is absent because that node has no running services, SHALL be marked as missing, whether the view expects it or has it as optional, and the tooltip SHALL name that node.

#### Scenario: Optional part of a node that left
- **WHEN** the optional role `pressure.pressure` of the distributed `hotel1.slot1` was provided by `SOTEX_pressure`, whose services then stopped
- **THEN** its widgets carry the missing mark, not the faint style, and the tooltip names `SOTEX_pressure`

#### Scenario: Node only disconnected
- **WHEN** `SOTEX_pressure` loses its connection while its services keep running
- **THEN** its widgets keep the last values with the mark of a disconnected node

#### Scenario: After a restart of the service
- **WHEN** the service restarts while `SOTEX_pressure` is off, and `hotel1.slot1` is opened
- **THEN** the widgets of `pressure.pressure` carry the missing mark, and the tooltip names `SOTEX_pressure`

#### Scenario: Node forgotten
- **WHEN** the user forgets `SOTEX_pressure`
- **THEN** the widgets of the optional `pressure.pressure` are faint again
