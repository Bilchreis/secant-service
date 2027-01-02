# acquisition-recording Specification

## Purpose
Keeps the full data of SECoP acquisition channels, as returned by their `get_data` command, for every acquisition cycle of a recorded session. A channel's `value` is only a reduced live preview; this data is the scientific record.

## Requirements

### Requirement: Recordable channels
A channel SHALL be recorded when an AcquisitionController of the session's node lists it in `acquisition_channels`, it is an AcquisitionChannel, and it has a `get_data` command without argument whose result is a `matrix` or an array of `double` or `int` members. A command named `_get_data` (as frappy nodes export it before frappy knows `get_data`) SHALL count as `get_data` when the channel has no `get_data`. Other channels of the controller SHALL be ignored for data recording.

#### Scenario: nodebook potentiostat
- **WHEN** controller `ctrl` lists `{"t": "time", "u": "voltage", "i": "current"}` and each channel's `get_data` returns an array of `double`
- **THEN** `time`, `voltage` and `current` are recordable channels of `ctrl`

#### Scenario: frappy's custom command name
- **WHEN** a listed channel has `_get_data` returning an array of `double`, and no `get_data`
- **THEN** the channel is recordable, and its data is fetched with `_get_data`

#### Scenario: Both names
- **WHEN** a listed channel has both `get_data` and `_get_data`
- **THEN** its data is fetched with `get_data`

#### Scenario: Matrix channel
- **WHEN** a listed channel's `get_data` returns a `matrix` with `elementtype` `"<u4"`
- **THEN** the channel is recordable

#### Scenario: Channel without usable get_data
- **WHEN** a listed channel has no `get_data` command, or its result is a string, struct, tuple or array of `bool`
- **THEN** the channel is not recorded, and the other channels of the controller still are

#### Scenario: Missing module
- **WHEN** `acquisition_channels` names a module the node does not have
- **THEN** that role is skipped without an error

### Requirement: Cycle start
An acquisition cycle of a controller SHALL open when the controller's recorded `status` enters the BUSY group (300–399) from outside it, unless the new code is in the Preparing sub-state (340–349). The cycle's start time SHALL be the timestamp of that status reading.

#### Scenario: go from IDLE
- **WHEN** the controller's status goes from 100 IDLE to 300 BUSY with timestamp 10:00:00.250
- **THEN** a cycle opens for that controller, starting at 10:00:00.250

#### Scenario: prepare is not a cycle
- **WHEN** the status goes from 100 IDLE to 340 PREPARING and then to 150 PREPARED
- **THEN** no cycle opens

### Requirement: Cycle end
An open cycle SHALL end at the first status reading outside the BUSY group whose code is not in the Prepared sub-state (150–159, 250–259, 450–459). Its end time SHALL be that reading's timestamp, and its end status SHALL be that reading's code and text. Status changes within BUSY, and Prepared states, SHALL NOT end it.

#### Scenario: Ends in IDLE
- **WHEN** an open cycle's controller goes from 300 BUSY to 100 IDLE at 10:20:00
- **THEN** the cycle ends at 10:20:00 with end status 100

#### Scenario: Ends in ERROR
- **WHEN** the controller goes from BUSY to 400 ERROR "overload"
- **THEN** the cycle ends with end status 400 "overload"

#### Scenario: hold and continue
- **WHEN** the controller goes BUSY → 150 PREPARED (after `hold`) → BUSY (after `go`) → 100 IDLE
- **THEN** it is one cycle, from the first BUSY to the IDLE

#### Scenario: stop while held
- **WHEN** a held cycle's controller goes from 150 PREPARED to 100 IDLE after `stop`
- **THEN** the cycle ends at the IDLE reading

### Requirement: Fetch at cycle end
When a cycle of a controller that is not fetched incrementally ends, the service SHALL call `get_data` once on each recordable channel of the controller and store each result with the cycle. It SHALL do so for every node with recordable channels, without a setting. It SHALL NOT call `get_data` while the cycle is open, and SHALL NOT fetch a cycle a second time once its data is stored. `_get_data_since` (see "Incremental fetching") MAY be called while a cycle is open.

#### Scenario: Normal cycle
- **WHEN** a cycle of `ctrl` ends in IDLE
- **THEN** `get_data` is called once on each of `time`, `voltage` and `current`, and the three results are stored with that cycle

#### Scenario: No fetch while BUSY
- **WHEN** a cycle is open for an hour
- **THEN** no `get_data` is sent during that hour

### Requirement: Catch-up fetch
A cycle that ended (or ended while the service was disconnected or stopped) without its data stored SHALL be fetched once when the node is connected and active again and the controller is not BUSY. A cycle found open at reconnect whose controller is no longer BUSY SHALL be ended at the controller's current status reading, then fetched.

#### Scenario: Disconnect at cycle end
- **WHEN** the connection drops at 10:19 during a cycle, the node ends the acquisition at 10:20 and the connection returns at 10:30 with status 100 IDLE timestamped 10:20
- **THEN** the cycle ends at 10:20 and its data is fetched once after the reconnect, marked as a catch-up fetch

#### Scenario: Next cycle already running
- **WHEN** at reconnect the controller is BUSY again, and the previous cycle had already ended without its data
- **THEN** that cycle is not fetched, and it is marked as incomplete with no channel data

### Requirement: Live sessions only
`get_data` SHALL only be sent for the session whose node is currently connected and recorded. Opening a session from the database SHALL NOT send any command to a node.

#### Scenario: Archived session
- **WHEN** a user opens an archived session with an unfetched cycle on the session page
- **THEN** no `get_data` is sent

### Requirement: Stored channel data
Each fetched channel SHALL be stored with its cycle: the `get_data` result datainfo, the element type, the length of each dimension, the unit, and the samples. The samples MAY be stored compressed, but SHALL read back byte for byte as fetched. A `matrix` SHALL keep the element type and byte order it was received in. An array result SHALL be kept as little-endian `"<f8"` (`double` members) or `"<i8"` (`int` members) with one dimension, so array and matrix data are read the same way.

#### Scenario: Array of double
- **WHEN** `get_data` returns `[0.0, 0.5, 1.0]` for an array-of-`double` result with unit `"V"`
- **THEN** the stored data has element type `"<f8"`, lengths `[3]`, unit `"V"`, and reads back as 24 bytes holding 0.0, 0.5, 1.0

#### Scenario: Matrix
- **WHEN** `get_data` returns `{"len": [2, 3], "blob": "AACAPwAAAEAAAEBAAACAQAAAoEAAAMBA"}` for a `"<f4"` matrix with names `["x", "y"]`
- **THEN** the stored data has element type `"<f4"`, lengths `[2, 3]` and reads back as the 24 decoded bytes, first dimension fastest

#### Scenario: Unusable result
- **WHEN** a result does not match the channel's datainfo (wrong dimension count, blob size not matching `len` and element size, non-numeric array member)
- **THEN** that channel is not stored, the reason is logged, and the cycle is marked incomplete

#### Scenario: Not a number
- **WHEN** a channel's samples hold NaN with a payload, infinities and negative zero
- **THEN** they read back with exactly the same bytes

#### Scenario: Recorded before samples were compressed
- **WHEN** a cycle stored uncompressed by an earlier version is read
- **THEN** its samples and thinned copy read as before

### Requirement: Thinned copy
Each stored one-dimensional channel SHALL be readable as a thinned copy of at most about 20 000 points for plotting. The copy SHALL NOT be stored when the cycle's stride is 1, since it would hold every sample; the samples themselves are read instead. All one-dimensional channels of a cycle SHALL be thinned with the same stride, the smallest that keeps the longest of them within that limit, so thinned channels stay paired by index.

#### Scenario: Long channel
- **WHEN** a channel of 1 000 000 samples is stored
- **THEN** its thinned copy holds every 50th sample, starting at index 0, at most 20 000 points

#### Scenario: Short channel
- **WHEN** a channel of 5 000 samples is stored, and no channel of its cycle has more than 20 000
- **THEN** a plot reads all 5 000 samples, and no second copy of them is stored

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

### Requirement: Aligned rows
For an aligned cycle with a `t` role channel, the service SHALL return chosen channels as rows `[t_us, v1, …, vn]`, one per sample index in index order, where `t_us` is the sample's time in microseconds since the Unix epoch. For a `t` channel of relative offsets that SHALL be the cycle's time origin plus the `t` value in seconds, the origin being the cycle's `acquisition` id when it has one, and its start otherwise. For absolute Unix times it SHALL be the `t` value itself. A sample whose `t` is not finite SHALL be left out. Unless full data is asked for, it SHALL return the thinned samples (see "Thinned copy").

#### Scenario: Rows from a cycle
- **WHEN** a cycle starting at 10:00:00 has `t = [0.0, 0.5]`, `u = [1.0, 1.1]`, `i = [2.0, 2.2]` and rows for `u` and `i` are requested
- **THEN** the result is `[[t0, 1.0, 2.0], [t0 + 500000, 1.1, 2.2]]`, with `t0` 10:00:00 in microseconds

#### Scenario: Acquisition id as origin
- **WHEN** a cycle starting at 10:00:01 has the acquisition id of 10:00:00.200 and `t = [0.0]`
- **THEN** the first row's time is 10:00:00.200

#### Scenario: Absolute times
- **WHEN** a cycle's `t` channel holds absolute Unix times, `[1700000100.25]`
- **THEN** the first row's time is 1700000100.25 seconds, without the cycle's start added

#### Scenario: Not aligned
- **WHEN** rows are requested for a cycle whose channels are not aligned, or which has no `t` channel
- **THEN** an error is returned and no rows

### Requirement: Recording does not disturb live work
Fetching and storing cycle data SHALL NOT delay the recording of parameter values, recording spans or live plots, and a failure in it SHALL NOT stop or restart them, however often it happens. If a process that records acquisitions goes down, the others SHALL go on, and it SHALL be started again, at once the first time and then after pauses that grow up to a minute. It SHALL then fetch an incremental acquisition that it has missed, if the node still holds it. Interactive commands sent by users SHALL keep their normal timeout.

#### Scenario: Large get_data
- **WHEN** a `get_data` reply of 1 000 000 points arrives within the client's command timeout
- **THEN** parameter values of the node keep being recorded while it is received and stored, and the fetch succeeds

#### Scenario: Recorder fails
- **WHEN** storing a cycle fails with an unexpected error
- **THEN** the error is logged, and the session's value recording and recording spans continue unchanged

#### Scenario: Recorder fails at every start
- **WHEN** the acquisition recording of an incremental controller crashes each time it starts
- **THEN** the session's value recording, its recording spans and the acquisition recording of its other controllers continue unchanged, and once it can start again its unfinished cycles are continued

### Requirement: Cycle data lifetime
Cycles and their channel data SHALL belong to their session and SHALL be deleted with it. A session's disk size SHALL include its stored channel data, counted as stored, after compression.

#### Scenario: Purging a session
- **WHEN** a trashed session with cycles is purged
- **THEN** its cycles and channel data are deleted too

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
