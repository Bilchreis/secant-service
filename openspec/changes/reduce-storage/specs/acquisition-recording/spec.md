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
Each stored one-dimensional channel SHALL be readable as a thinned copy of at most about 20 000 points for plotting. The copy SHALL NOT be stored when it would hold every sample; the samples themselves are read instead. All one-dimensional channels of a cycle SHALL be thinned with the same stride, the smallest that keeps the longest of them within that limit, so thinned channels stay paired by index.

#### Scenario: Long channel
- **WHEN** a channel of 1 000 000 samples is stored
- **THEN** its thinned copy holds every 50th sample, starting at index 0, at most 20 000 points

#### Scenario: Short channel
- **WHEN** a channel of 5 000 samples is stored
- **THEN** a plot reads all 5 000 samples, and no second copy of them is stored

#### Scenario: Different lengths
- **WHEN** one channel of a cycle has 20 000 samples and another 20 005
- **THEN** both are thinned with stride 2

### Requirement: Cycle data lifetime
Cycles and their channel data SHALL belong to their session and SHALL be deleted with it. A session's disk size SHALL include its stored channel data, counted as stored, after compression.

#### Scenario: Purging a session
- **WHEN** a trashed session with cycles is purged
- **THEN** its cycles and channel data are deleted too
