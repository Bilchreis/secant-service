# Spec Delta

## MODIFIED Requirements

### Requirement: Index alignment
Channels of one cycle need not have the same number of samples: some get a sample only for some records. Channels of one complete cycle SHALL count as aligned when they belong to the same controller, are one-dimensional, and have equal lengths in that cycle. The cycle's sample count SHALL be the most samples any of its channels has.

#### Scenario: Equal columns
- **WHEN** `time`, `voltage` and `current` each have 42 000 samples
- **THEN** they are aligned and the cycle's sample count is 42 000

#### Scenario: Unequal lengths
- **WHEN** `time` has 42 000 and `current` 41 999 samples
- **THEN** the cycle's sample count is 42 000, and `time` and `current` are not aligned

#### Scenario: A channel with a sample for only some records
- **WHEN** a cycle's `t` and `potential` have 600 samples and `waveform_index` has none
- **THEN** the cycle's sample count is 600, and `t` and `potential` are aligned

### Requirement: End of an incremental cycle
An incrementally fetched cycle SHALL be finalised once every channel has replied with `complete` true and `start + n == total`: each channel's samples are joined into its channel data as recorded, and the parts stored while it ran are deleted after the cycle is stored as done. If the cycle is still open then, it SHALL end at the controller's current status reading (at its own start, if that reading is older), unless that status is BUSY outside Preparing. An open cycle with at least one channel complete SHALL end the same way, and is then finalised like any ended cycle. Preparing alone SHALL NOT end a cycle: nodebook passes it within one acquisition when it reloads its queue.

#### Scenario: prepare during a run
- **WHEN** the controller goes BUSY → 340 PREPARING → 150 PREPARED and the node then reports the acquisition complete
- **THEN** the cycle ends at the PREPARED reading and is finalised as complete

#### Scenario: Queue reload during a run
- **WHEN** the controller goes BUSY → 340 PREPARING → BUSY with the same acquisition id
- **THEN** the cycle stays open and gets every sample of the acquisition

#### Scenario: A short acquisition after prepare
- **WHEN** after `prepare` during a run the poll at Preparing fails, and `go` starts acquisition B, which ends before the next poll
- **THEN** the first cycle ends at B's time with what it has, and B gets its own cycle with its samples

#### Scenario: No samples
- **WHEN** an acquisition ends with `total` 0 on every channel
- **THEN** the cycle is complete, with sample count 0 and an empty channel data row per channel

#### Scenario: A channel without samples
- **WHEN** an acquisition ends with 11 samples on `t` and `potential` and `total` 0 on `waveform_potential`
- **THEN** the cycle is complete, `t` and `potential` keep their 11 samples, and `waveform_potential` gets an empty channel data row

#### Scenario: Complete while BUSY
- **WHEN** the node reports the acquisition complete while the controller's status is still 300 BUSY
- **THEN** the cycle stays open until the status leaves BUSY

#### Scenario: A lagging channel catches up
- **WHEN** during an open cycle `t` has 8 samples, `i` catches up from 5 to 8, and no channel gets more than 8
- **THEN** the open cycle is updated and its plots are told, though its sample count stays 8

### Requirement: Finalising an incremental cycle early
An ended incremental cycle whose channels still miss samples after three polls SHALL be handed to the database finaliser with the samples it has, and not be complete. So SHALL one whose controller opens a new cycle, and an older unfinished cycle found at start. Finalising chunks SHALL run independently of live polling, and orphaned cycles with unjoined chunks from stopped or archived sessions SHALL be swept and finalised automatically.

#### Scenario: Non-blocking finalisation
- **WHEN** a finished cycle is being joined in the database while a new acquisition starts on the same controller
- **THEN** the new acquisition is polled and stores chunks without waiting for the previous cycle's finalisation to complete

#### Scenario: Orphaned chunks after session archive or service restart
- **WHEN** a session stops or is archived with an unfinished cycle that has stored chunks
- **THEN** the finaliser joins the stored chunks into channel data, marks the cycle done and incomplete, and deletes the chunks

#### Scenario: A channel stops answering
- **WHEN** a cycle has ended and one channel's `_get_data_since` times out on three polls
- **THEN** the cycle is finalised with the samples stored so far for every channel, and is not complete

#### Scenario: Channels of different lengths
- **WHEN** a cycle is finalised early with 8 samples stored for `t` and `u` and 5 for `i`
- **THEN** `t` and `u` keep 8 samples and `i` keeps 5, the cycle's sample count is 8, and rows of `u` and `i` are read up to the 5th sample
