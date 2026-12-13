# Spec Delta

## ADDED Requirements

### Requirement: A cycle as the session interval
When the session page shows its session bar (`session-interval`), each listed cycle SHALL offer an action that sets the session interval to the cycle's start and end, or to its start and the session's end for a cycle still running, kept inside the session as it is at the time of the action (a session still recording grows after the page opened). The plot SHALL then show that interval.

#### Scenario: Finished cycle
- **WHEN** the user picks a cycle that ran from 15:45:00 to 16:53:00
- **THEN** the interval is 15:45:00–16:53:00, and the plot and the address show it

#### Scenario: Running cycle
- **WHEN** the user picks a running cycle that started at 16:00 in a session ending at 16:12
- **THEN** the interval is 16:00–16:12

#### Scenario: Cycle after the page opened
- **WHEN** the page opened at 16:12 on a session still recording, and the user picks a cycle that ran from 16:20 to 16:25
- **THEN** the interval is 16:20–16:25

#### Scenario: Session without a bar
- **WHEN** the session has no recording spans
- **THEN** its cycles offer no such action
