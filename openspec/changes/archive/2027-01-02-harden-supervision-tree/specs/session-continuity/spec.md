# Spec Delta

## ADDED Requirements

### Requirement: A new session holds only values of its own description
When a node reconnects with a changed description, its new session SHALL contain only values the node sent after the reconnect. A value the node sends again with its earlier timestamp SHALL be stored with that timestamp.

#### Scenario: Node sends new values
- **WHEN** a node reconnects with a changed description and sends its current values, at once or after some seconds
- **THEN** the new session has these values and none from before the reconnect

#### Scenario: Parameter with an error
- **WHEN** a parameter had a value before, and after the reconnect with a changed description the node only reports an error for it
- **THEN** the new session has no reading of this parameter

#### Scenario: Node repeats an unchanged value
- **WHEN** the node sends a value again after the reconnect, with the timestamp it had before
- **THEN** the new session has this value with that timestamp

#### Scenario: Description unchanged
- **WHEN** a node reconnects with the same description
- **THEN** its session continues, and a reading it repeats exactly (the same timestamp, value and qualifiers) is not stored twice
