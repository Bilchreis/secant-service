# Spec Delta

## ADDED Requirements

### Requirement: A cycle as the session interval
When the session page shows its session bar (`session-interval`), each listed cycle SHALL offer an action that sets the session interval to the cycle's start and end, or to its start and the session's end for a cycle still running, kept inside the session. The plot SHALL then show that interval.

#### Scenario: Finished cycle
- **WHEN** the user picks a cycle that ran from 15:45:00 to 16:53:00
- **THEN** the interval is 15:45:00–16:53:00, and the plot and the address show it

#### Scenario: Running cycle
- **WHEN** the user picks a running cycle that started at 16:00 in a session the page took to end at 16:12
- **THEN** the interval is 16:00–16:12

#### Scenario: Session without a bar
- **WHEN** the session has no recording spans
- **THEN** its cycles offer no such action
