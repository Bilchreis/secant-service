# Spec Delta

## ADDED Requirements

### Requirement: Commands run by a view's own component
A component that a view body renders SHALL be able to run a command with an argument it built. The service SHALL treat such a run as it treats a command widget's: refused without sending anything unless the view declares the command for the role and the page shows the node's current session while it is connected, the argument validated against the command's argument datainfo, and at most one run of a command pending per page.

#### Scenario: A component runs a declared command
- **WHEN** a view's component runs `_move` of role `queue` with the argument `{"ids": ["a"], "position": 0}` in a live view
- **THEN** the service sends `do <module>:_move` with that argument

#### Scenario: A command the view does not declare
- **WHEN** a view's component runs a command the view does not declare for that role
- **THEN** nothing is sent to the node

#### Scenario: Invalid argument
- **WHEN** a view's component runs a command with an argument that does not fit the command's argument datainfo
- **THEN** nothing is sent, and the validation error is available to the component

#### Scenario: Historical view
- **WHEN** a view's component runs a command while its body is rendered in a historical view
- **THEN** nothing is sent to the node and nothing fails

#### Scenario: Node disconnected
- **WHEN** a view's component runs a command while the node is disconnected
- **THEN** nothing is sent to the node

### Requirement: Feedback for commands run by a component
For a command run by a view's component the service SHALL make available to the body and its components that the run is pending, and then whether the node accepted it or the error it replied with, in the same place and form as for a command widget of that role and command. A command widget for the same role and command on the page SHALL show the same state.

#### Scenario: The node refuses
- **WHEN** the node replies to a command run by a component with an error
- **THEN** the component's next render can show that error

#### Scenario: Second run while one is pending
- **WHEN** a component runs a command again before the first run is answered
- **THEN** only the first run is sent
