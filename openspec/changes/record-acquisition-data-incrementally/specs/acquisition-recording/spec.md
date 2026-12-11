# Spec Delta

## ADDED Requirements

### Requirement: Incremental controllers
A controller SHALL be fetched incrementally when every one of its recordable channels has the interface class `_BufferedAcquisitionChannel` and a `_get_data_since` command with an `int` argument whose result is a struct with a `matrix` member `data`. Controllers with any other recordable channel SHALL be fetched at cycle end only. The service SHALL NOT call `get_data` on a controller fetched incrementally.

#### Scenario: Mixed controller
- **WHEN** one channel of a controller has `_get_data_since` and another has only `get_data`
- **THEN** the controller is fetched once at cycle end with `get_data`

### Requirement: Incremental fetching
While a cycle of an incrementally fetched controller is open, and after it ended until it is finalised, the service SHALL call `_get_data_since` on each channel every 2 seconds, when the cycle ends, and when its controller enters Preparing. It SHALL start at the next index it has not stored, and ask again at once while `start + n < total`. It SHALL store every reply's samples with the cycle as they arrive, so they survive a restart.

#### Scenario: Chunks while BUSY
- **WHEN** a cycle is open, the node holds 25 samples and its `_max_chunk` is 10
- **THEN** each channel is asked for indices 0, 10 and 20 in one poll, all 25 samples are stored, and the cycle's sample count is 25

#### Scenario: Hold
- **WHEN** the controller is held (Prepared) and the node holds more samples than were stored
- **THEN** the next poll stores the new samples, and the cycle stays open


#### Scenario: Recorder restart
- **WHEN** the recorder restarts, in the same session, while a cycle with 25 stored samples per channel is open
- **THEN** the next poll asks each channel for index 25

#### Scenario: Status after a reconnect
- **WHEN** recording becomes possible again and a poll finds the node's acquisition complete before the node has resent the controller's status
- **THEN** the cycle waits for that status and ends at it, not at the status from before

### Requirement: Late replies
A `_get_data_since` reply whose `start` is not `min(index asked for, total)`, or whose acquisition id is older than the cycle's, SHALL be ignored as a late reply. An older id is not late before the node has confirmed the cycle's id since recording last became possible: it is another acquisition (a node restarted with its clock set back).

#### Scenario: Late reply
- **WHEN** a reply for index 0 arrives to a request for index 15
- **THEN** it is ignored, the request is sent again, and no sample is stored twice

#### Scenario: Late reply of the previous acquisition
- **WHEN** a cycle has id B and a reply with the older id A arrives
- **THEN** it is ignored, and the cycle stays open with id B

#### Scenario: Node restarted mid-run with its clock set back
- **WHEN** a cycle with id A is open, the node reconnects, and the first reply has the lower id C
- **THEN** that cycle is done with what it has, and a cycle with id C opens

### Requirement: Acquisition identity
An incrementally fetched cycle SHALL be created from the node's positive `acquisition` id when a `_get_data_since` reply brings an id not yet recorded for that controller in the current session, with its start time derived from that id. An acquisition that ends before any `_get_data_since` reply arrives SHALL leave no empty cycle row. An already-recorded acquisition id returned after a reconnect or recorder restart SHALL NOT create a duplicate cycle.

#### Scenario: A short cycle and the next go
- **WHEN** a run ends before any poll reply arrives, and another client's `go` starts acquisition B before a reply arrives
- **THEN** no empty row is created for the missed run, and acquisition B gets its own cycle with B's samples

#### Scenario: Reconnect while node holds finished acquisition
- **WHEN** acquisition A finished and the node reconnects or the recorder restarts while the node still serves acquisition A
- **THEN** no duplicate cycle is created for A

### Requirement: Another acquisition
A reply with a newer id, or an older one the previous requirement doesn't treat as late, SHALL end the cycle with the samples stored so far, marked incomplete unless every channel had given its last sample. If that cycle was open, it SHALL end at the new id's time (at its own start if that is later), and a new cycle SHALL open at the new id's time with the new id. If it had ended but is still its controller's latest cycle, it SHALL end at the new id's time if that is earlier, and a cycle SHALL be recorded for the new id the same way. Id 0 (a node without an acquisition) SHALL end the cycle without opening one, also a cycle without an id yet. After id 0 or a lower id, the controller's ids seen before SHALL no longer refuse an id.

#### Scenario: Another client restarted the acquisition
- **WHEN** a cycle with id A and 5 stored samples is open, and a poll gets id B
- **THEN** that cycle is done with the 5 samples and not complete, and a cycle with id B opens, starting at time B

### Requirement: End of an incremental cycle
An incrementally fetched cycle SHALL be finalised once every channel has replied with `complete` true and `start + n == total`: its samples are joined into the channel data, all cut at the shortest channel, and the parts stored while it ran are deleted after the cycle is stored as done. If the cycle is still open then, it SHALL end at the controller's current status reading (at its own start, if that reading is older), unless that status is BUSY outside Preparing. An open cycle with at least one channel complete SHALL end the same way, and is then finalised like any ended cycle. Preparing alone SHALL NOT end a cycle: nodebook passes it within one acquisition when it reloads its queue.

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

#### Scenario: Complete while BUSY
- **WHEN** the node reports the acquisition complete while the controller's status is still 300 BUSY
- **THEN** the cycle stays open until the status leaves BUSY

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
- **THEN** every channel keeps 5 samples, and the cycle's sample count is 5

## MODIFIED Requirements

### Requirement: Fetch at cycle end
When a cycle of a controller that is not fetched incrementally ends, the service SHALL call `get_data` once on each recordable channel of the controller and store each result with the cycle. It SHALL do so for every node with recordable channels, without a setting. It SHALL NOT call `get_data` while the cycle is open, and SHALL NOT fetch a cycle a second time once its data is stored. `_get_data_since` (see "Incremental fetching") MAY be called while a cycle is open.

#### Scenario: Normal cycle
- **WHEN** a cycle of `ctrl` ends in IDLE
- **THEN** `get_data` is called once on each of `time`, `voltage` and `current`, and the three results are stored with that cycle

#### Scenario: No full fetch while BUSY
- **WHEN** a cycle is open for an hour
- **THEN** no `get_data` is sent during that hour

### Requirement: Thinned copy
Each stored one-dimensional channel SHALL also keep a thinned copy of at most about 20 000 points for plotting. All one-dimensional channels of a cycle SHALL be thinned with the same stride, the smallest that keeps the longest of them within that limit, so thinned channels stay paired by index.

#### Scenario: Long channel
- **WHEN** a channel of 1 000 000 samples is stored
- **THEN** its thinned copy holds every 50th sample, starting at index 0, at most 20 000 points

#### Scenario: Short channel
- **WHEN** a channel of 5 000 samples is stored
- **THEN** its thinned copy holds all 5 000 samples

#### Scenario: Different lengths
- **WHEN** one channel of a cycle has 20 000 samples and another 20 005
- **THEN** both are thinned with stride 2

### Requirement: Truncated and complete cycles
A cycle SHALL be marked truncated when any stored channel's number of samples reached the `maxlen` of its datainfo: an array's `maxlen`, or the last entry of a matrix's `maxlen` (its sample dimension), since the node may have dropped samples. A cycle SHALL be marked complete only when every recordable channel's data was stored in full.

#### Scenario: Buffer full
- **WHEN** a channel with `maxlen` 100 000 returns 100 000 samples
- **THEN** the cycle is marked truncated

#### Scenario: Samples that are arrays
- **WHEN** a matrix channel with `maxlen` `[3, 100000]` returns `len` `[3, 500]`
- **THEN** the cycle is not marked truncated

#### Scenario: Buffer smaller than declared
- **WHEN** a channel whose datainfo declares `maxlen` 1 000 000 returns 100 000 samples, its node's actual buffer size
- **THEN** the cycle is not marked truncated, since only the declared `maxlen` is known

#### Scenario: One channel failed
- **WHEN** `get_data` of `current` fails with an error reply on every attempt, while `time` and `voltage` are stored
- **THEN** the cycle keeps the two stored channels and is not complete

#### Scenario: Reply slower than the command timeout
- **WHEN** the reply to `get_data` of `current` does not arrive within the client's command timeout on any attempt
- **THEN** `current` is missing from the cycle, the cycle is not complete, and the log names the timeout

#### Scenario: End missed
- **WHEN** an incrementally fetched cycle ends because the node started another acquisition
- **THEN** the cycle is not complete and not truncated

### Requirement: Aligned rows
For an aligned cycle with a `t` role channel, the service SHALL return chosen channels as rows `[t_us, v1, …, vn]`, one per sample index in index order, where `t_us` is the cycle's time origin plus the `t` channel's value in seconds, in microseconds since the Unix epoch. The time origin SHALL be the cycle's `acquisition` id when it has one, and its start otherwise. It SHALL read the thinned copies unless full data is asked for.

#### Scenario: Rows from a cycle
- **WHEN** a cycle starting at 10:00:00 has `t = [0.0, 0.5]`, `u = [1.0, 1.1]`, `i = [2.0, 2.2]` and rows for `u` and `i` are requested
- **THEN** the result is `[[t0, 1.0, 2.0], [t0 + 500000, 1.1, 2.2]]`, with `t0` 10:00:00 in microseconds

#### Scenario: Acquisition id as origin
- **WHEN** a cycle starting at 10:00:01 has the acquisition id of 10:00:00.200 and `t = [0.0]`
- **THEN** the first row's time is 10:00:00.200

#### Scenario: Not aligned
- **WHEN** rows are requested for a cycle whose channels are not aligned, or which has no `t` channel
- **THEN** an error is returned and no rows
