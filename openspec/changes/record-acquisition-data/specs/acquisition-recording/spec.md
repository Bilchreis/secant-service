# Spec Delta

## Purpose

Keeps the full data of SECoP acquisition channels, as returned by their `get_data` command, for every acquisition cycle of a recorded session. A channel's `value` is only a reduced live preview; this data is the scientific record.

## ADDED Requirements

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
When a cycle ends, the service SHALL call `get_data` once on each recordable channel of the controller and store each result with the cycle. It SHALL do so for every node with recordable channels, without a setting. It SHALL NOT call `get_data` while the cycle is open, and SHALL NOT fetch a cycle a second time once its data is stored.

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
- **WHEN** a user opens an archived session with an unfetched cycle in the data browser
- **THEN** no `get_data` is sent

### Requirement: Stored channel data
Each fetched channel SHALL be stored with its cycle: the `get_data` result datainfo, the element type, the length of each dimension, the unit, and the raw samples. A `matrix` SHALL be stored as received. An array result SHALL be stored as little-endian `"<f8"` (`double` members) or `"<i8"` (`int` members) with one dimension, so array and matrix data are read the same way.

#### Scenario: Array of double
- **WHEN** `get_data` returns `[0.0, 0.5, 1.0]` for an array-of-`double` result with unit `"V"`
- **THEN** the stored data has element type `"<f8"`, lengths `[3]`, unit `"V"`, and 24 bytes holding 0.0, 0.5, 1.0

#### Scenario: Matrix
- **WHEN** `get_data` returns `{"len": [2, 3], "blob": "AACAPwAAAEAAAEBAAACAQAAAoEAAAMBA"}` for a `"<f4"` matrix with names `["x", "y"]`
- **THEN** the stored data has element type `"<f4"`, lengths `[2, 3]` and the 24 decoded bytes, first dimension fastest

#### Scenario: Unusable result
- **WHEN** a result does not match the channel's datainfo (wrong dimension count, blob size not matching `len` and element size, non-numeric array member)
- **THEN** that channel is not stored, the reason is logged, and the cycle is marked incomplete

### Requirement: Thinned copy
Each stored one-dimensional channel SHALL also keep a thinned copy of at most about 20 000 points for plotting, taken at the same sample indices in every channel of the cycle that has the same length, so thinned channels stay paired by index.

#### Scenario: Long channel
- **WHEN** a channel of 1 000 000 samples is stored
- **THEN** its thinned copy holds every 50th sample, starting at index 0, at most 20 000 points

#### Scenario: Short channel
- **WHEN** a channel of 5 000 samples is stored
- **THEN** its thinned copy holds all 5 000 samples

### Requirement: Truncated and complete cycles
A cycle SHALL be marked truncated when any stored channel's length reached the `maxlen` of its datainfo, since the node may have dropped its oldest samples. A cycle SHALL be marked complete only when every recordable channel's data was stored.

#### Scenario: Buffer full
- **WHEN** a channel with `maxlen` 100 000 returns 100 000 samples
- **THEN** the cycle is marked truncated

#### Scenario: Buffer smaller than declared
- **WHEN** a channel whose datainfo declares `maxlen` 1 000 000 returns 100 000 samples, its node's actual buffer size
- **THEN** the cycle is not marked truncated, since only the declared `maxlen` is known

#### Scenario: One channel failed
- **WHEN** `get_data` of `current` fails with an error reply on every attempt, while `time` and `voltage` are stored
- **THEN** the cycle keeps the two stored channels and is not complete

#### Scenario: Reply slower than the command timeout
- **WHEN** the reply to `get_data` of `current` does not arrive within the client's command timeout on any attempt
- **THEN** `current` is missing from the cycle, the cycle is not complete, and the log names the timeout

### Requirement: Index alignment
Channels of one cycle SHALL count as aligned when they belong to the same controller, are one-dimensional, and have equal lengths in that cycle. The cycle's sample count SHALL be that common length; a cycle without such a common length SHALL have no sample count.

#### Scenario: Equal columns
- **WHEN** `time`, `voltage` and `current` each have 42 000 samples
- **THEN** they are aligned and the cycle's sample count is 42 000

#### Scenario: Unequal lengths
- **WHEN** `time` has 42 000 and `current` 41 999 samples
- **THEN** the cycle has no sample count and its channels are not aligned

### Requirement: Aligned rows
For an aligned cycle with a `t` role channel, the service SHALL return chosen channels as rows `[t_us, v1, …, vn]`, one per sample index in index order, where `t_us` is the cycle start plus the `t` channel's value in seconds, in microseconds since the Unix epoch. It SHALL read the thinned copies unless full data is asked for.

#### Scenario: Rows from a cycle
- **WHEN** a cycle starting at 10:00:00 has `t = [0.0, 0.5]`, `u = [1.0, 1.1]`, `i = [2.0, 2.2]` and rows for `u` and `i` are requested
- **THEN** the result is `[[t0, 1.0, 2.0], [t0 + 500000, 1.1, 2.2]]`, with `t0` 10:00:00 in microseconds

#### Scenario: Not aligned
- **WHEN** rows are requested for a cycle whose channels are not aligned, or which has no `t` channel
- **THEN** an error is returned and no rows

### Requirement: Recording does not disturb live work
Fetching and storing cycle data SHALL NOT delay the recording of parameter values, recording spans or live plots, and a failure in it SHALL NOT stop or restart them. Interactive commands sent by users SHALL keep their normal timeout.

#### Scenario: Large get_data
- **WHEN** a `get_data` reply of 1 000 000 points arrives within the client's command timeout
- **THEN** parameter values of the node keep being recorded while it is received and stored, and the fetch succeeds

#### Scenario: Recorder fails
- **WHEN** storing a cycle fails with an unexpected error
- **THEN** the error is logged, and the session's value recording and recording spans continue unchanged

### Requirement: Cycle data lifetime
Cycles and their channel data SHALL belong to their session and SHALL be deleted with it. A session's disk size SHALL include its stored channel data.

#### Scenario: Purging a session
- **WHEN** a trashed session with cycles is purged
- **THEN** its cycles and channel data are deleted too
