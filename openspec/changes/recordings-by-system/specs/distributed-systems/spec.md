# Spec Delta

## MODIFIED Requirements

### Requirement: Missing nodes are reported
A node that belongs to a distributed system and has no running services SHALL be shown as missing, with the time it was last there if that is known. It SHALL no longer be shown as missing when it returns, with or without its part; without it, it SHALL no longer belong to the system. With no node left and no conflict, the system SHALL be listed among the recorded systems instead of on the Systems page (`system-recordings`), and its page SHALL still name the missing nodes.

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
