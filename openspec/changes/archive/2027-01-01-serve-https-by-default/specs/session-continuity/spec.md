# Spec Delta

## MODIFIED Requirements

### Requirement: A second start on the same port does no harm
When the service is started while its web port is taken or can't be opened, it SHALL end before it connects to a node or changes a session, a recording span or an acquisition cycle, and say why in its log.

#### Scenario: Started twice
- **WHEN** the service is started a second time on the same host and port
- **THEN** the second one ends and names the port, and the sessions and recording spans of the first are unchanged

#### Scenario: Port that is not allowed
- **WHEN** `PORT` is 443 and the service has no right to open it
- **THEN** the service ends and says so, and no node was connected
