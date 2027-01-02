# Spec Delta

## ADDED Requirements

### Requirement: A node in a handshake holds up no page
Pages SHALL show the last known state of every node without waiting for the node, also while it is slow to answer its identification or the request for its description.

#### Scenario: Dashboard during a handshake
- **WHEN** the dashboard is opened while a known node that had been recorded before takes 10 s to answer the request for its description
- **THEN** the page shows at once all nodes, and that node with its name and as connecting

#### Scenario: First handshake
- **WHEN** a node is connected for the first time, and the dashboard is opened before it has answered
- **THEN** the node is shown with its address and as connecting, not as disconnected

#### Scenario: Connection process crashed
- **WHEN** the process that holds the connection to a node has crashed, and the new one is in a handshake with the node
- **THEN** no page shows the node as connected, whether it was open before or is opened then
