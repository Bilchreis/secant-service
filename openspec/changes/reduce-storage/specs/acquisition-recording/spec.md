# Spec Delta

## MODIFIED Requirements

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

### Requirement: Cycle data lifetime
Cycles and their channel data SHALL belong to their session and SHALL be deleted with it. A session's disk size SHALL include its stored channel data, counted as stored, after compression.

#### Scenario: Purging a session
- **WHEN** a trashed session with cycles is purged
- **THEN** its cycles and channel data are deleted too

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
