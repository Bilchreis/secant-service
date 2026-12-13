# acquisition-cycle-browser Specification

## Purpose
Shows which acquisition cycles a recorded session holds, with their timing, outcome and data quality, so users can see what full acquisition data was kept for each session.

## Requirements

### Requirement: Cycles of a session
The session page of the data browser SHALL list the session's acquisition cycles, newest first. Each SHALL show its controller, start time, end time or that it is still running, duration, end status, sample count, stored channels and stored size. A session without cycles SHALL NOT show the list.

#### Scenario: Session with cycles
- **WHEN** the user opens `/browse/node/<uuid>` for a session with three recorded cycles of `ctrl`
- **THEN** the page lists the three cycles, newest first, each with controller `ctrl`, its start and end times, duration, end status, sample count, channel roles and size

#### Scenario: Running cycle
- **WHEN** a cycle of a live session is still open
- **THEN** it is listed as running, without end time, end status or data

#### Scenario: No acquisition node
- **WHEN** the session has no cycles
- **THEN** the session page shows no cycles section

### Requirement: Cycle quality markers
A listed cycle SHALL show whether it is truncated, whether it is incomplete (some channel's data missing) and whether its data came from a catch-up fetch after a reconnect. It SHALL show when a cycle has ended but its data has not been fetched yet.

#### Scenario: Truncated cycle
- **WHEN** a cycle is marked truncated
- **THEN** its row shows a truncated marker, explaining that the node's buffer was full and early samples may be missing

#### Scenario: Pending fetch
- **WHEN** a cycle has ended and its data is being fetched
- **THEN** its row shows that the data is pending, and shows the stored channels once they are stored, without a page reload for a live session

#### Scenario: Incomplete cycle
- **WHEN** a cycle has no data for one of its channels
- **THEN** its row shows an incomplete marker naming the missing channels

### Requirement: Long sessions
The cycle list SHALL load with a bounded number of queries regardless of the number of cycles, and SHALL NOT load channel samples.

#### Scenario: Thousands of cycles
- **WHEN** a week-long session holds 5 000 cycles
- **THEN** the page lists them in pages, and loading a page reads no sample data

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
