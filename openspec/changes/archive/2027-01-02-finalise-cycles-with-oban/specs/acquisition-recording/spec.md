# Spec Delta

## ADDED Requirements

### Requirement: No sample is deleted before it is stored
The parts that were stored while an incremental cycle ran SHALL be deleted only once the cycle's channel data holds their samples. A cycle SHALL be done only once every channel with stored parts is in its channel data. Until then it SHALL stay unfinished with all its parts, and joining it SHALL be repeated every few minutes while the service runs, until it succeeds.

#### Scenario: One channel is refused
- **WHEN** a cycle with the channels `t` and `u` is finalised, and the database refuses the data of `u`
- **THEN** the cycle stays unfinished, the parts of both channels are kept, and plots still show both

#### Scenario: Refused for a while
- **WHEN** the database takes the data of `u` at a later attempt
- **THEN** the cycle is done with both channels, complete if it had every sample, and its parts are deleted

#### Scenario: Samples after the end
- **WHEN** a cycle is done with 100 samples of `t`, and a part with samples 100 to 109 of `t` was stored by a recorder that had started again
- **THEN** `t` has 110 samples before the part is deleted

#### Scenario: Part that is stored already
- **WHEN** a cycle is done with 100 samples of `t`, and a part with samples 90 to 99 of `t` is found
- **THEN** `t` keeps its 100 samples, and the part is deleted

### Requirement: Finalising does not take a cycle from its recorder
A cycle SHALL NOT be finalised while its recorder fetches samples for it, or may still take it up after a start of the service. This SHALL hold also when finalising it was due before the service was stopped.

#### Scenario: Due before a restart
- **WHEN** joining a cycle of an active session failed, the service restarts, and the recorder fetches more samples of that acquisition
- **THEN** the cycle is joined only after the recorder has handed it over, with the samples fetched since
