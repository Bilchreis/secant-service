# Spec Delta

## MODIFIED Requirements

### Requirement: Finalising an incremental cycle early
An ended incremental cycle whose channels still miss samples after three polls SHALL be handed to the database finaliser with the samples it has, and not be complete. So SHALL one whose controller opens a new cycle, and an older unfinished cycle found at start. A cycle that has every sample and only waits to be joined SHALL stay complete in all these cases. Finalising chunks SHALL run independently of live polling, and orphaned cycles with unjoined chunks from archived sessions SHALL be swept and finalised automatically. An unfinished cycle of an active session SHALL NOT be swept because its recording has not started yet.

#### Scenario: Non-blocking finalisation
- **WHEN** a finished cycle is being joined in the database while a new acquisition starts on the same controller
- **THEN** the new acquisition is polled and stores chunks without waiting for the previous cycle's finalisation to complete

#### Scenario: Orphaned chunks after session archive or service restart
- **WHEN** a session is archived, also at the start of the service, with an unfinished cycle that has stored chunks
- **THEN** the finaliser joins the stored chunks into channel data, marks the cycle done, and incomplete unless it had every sample, and deletes the chunks

#### Scenario: Sweep before the session continues
- **WHEN** the service restarts during an acquisition, and the sweep runs before the node's session is being recorded again
- **THEN** the cycle stays open with its chunks, and the recorder carries it on

#### Scenario: A channel stops answering
- **WHEN** a cycle has ended and one channel's `_get_data_since` times out on three polls
- **THEN** the cycle is finalised with the samples stored so far for every channel, and is not complete

#### Scenario: Channels of different lengths
- **WHEN** a cycle is finalised early with 8 samples stored for `t` and `u` and 5 for `i`
- **THEN** `t` and `u` keep 8 samples and `i` keeps 5, the cycle's sample count is 8, and rows of `u` and `i` are read up to the 5th sample

## ADDED Requirements

### Requirement: Acquisitions continue after a service restart
When a session continues after a restart of the service, its unfinished cycles SHALL be continued as after a reconnect of the node, for both ways of fetching. Data the node still holds SHALL be stored with the cycle it belongs to, without a second cycle for the same acquisition. A controller fetched at cycle end gives no id with its data: if it ended several acquisitions during the pause, the data it holds is stored with the cycle that was unfinished, marked as a catch-up fetch.

#### Scenario: Restart during an incremental acquisition
- **WHEN** the service restarts while a cycle with 25 stored samples per channel is open, and the node keeps acquiring
- **THEN** the same cycle goes on from index 25 and ends up with every sample of the acquisition

#### Scenario: Acquisition ends during the pause
- **WHEN** a controller fetched at cycle end is BUSY when the service stops, and IDLE when the session continues
- **THEN** the cycle ends at the controller's status reading and its data is fetched once, marked as a catch-up fetch

#### Scenario: Stopped before the fetch
- **WHEN** a cycle had ended and the service stopped before its data was fetched
- **THEN** its data is fetched once after the session continues, if the controller is not BUSY

#### Scenario: Short incremental acquisition around the restart
- **WHEN** an incremental acquisition begins just before the service stops, without a stored cycle, and has ended when the session continues
- **THEN** it is stored as a cycle of that session, if the controller still holds it

#### Scenario: Stopped while samples are joined
- **WHEN** the service stops after it has received every sample of an incremental cycle, but before they are joined
- **THEN** the cycle is finalised as complete after the start, also if the node is off
