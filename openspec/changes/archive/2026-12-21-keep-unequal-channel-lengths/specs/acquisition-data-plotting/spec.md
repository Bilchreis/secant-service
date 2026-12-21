# Spec Delta

## MODIFIED Requirements

### Requirement: Transparent reads across chunks and finalised channel data
Plots reading acquisition data SHALL receive aligned one-dimensional samples regardless of whether a cycle is still running, awaiting finalisation, or finalised. Finalised cycles SHALL be read from stored channel data, and unfinished cycles SHALL be joined from their stored chunks on the fly. Channels of a complete cycle SHALL be paired by index only when their lengths match. Channels of an unfinished or incomplete cycle may lack their latest samples, so they SHALL be cut at the shortest requested channel; thinned copies SHALL be cut only when they were thinned with one stride. When a cycle transitions from chunks to finalised channel data, the plot SHALL keep displaying the cycle's data without an empty flash or duplicate samples, and SHALL read whether the finalised cycle is complete.

#### Scenario: In-progress incremental cycle
- **WHEN** an incremental acquisition cycle is open with 500 stored samples per channel in chunks and no finalised channel data yet
- **THEN** a plot reading that cycle receives all 500 samples aligned by index

#### Scenario: Unfinished cycle with unequal chunk lengths
- **WHEN** an open cycle has 500 stored samples for `t` and `u` and 480 for `i`
- **THEN** a plot reading `u` and `i` receives 480 aligned samples cut at the shortest channel

#### Scenario: Complete cycle with a channel of fewer samples
- **WHEN** a complete cycle has 500 samples for `t` and `u` and 2 for `waveform_index`
- **THEN** a plot reading `u` receives all 500 samples, and one reading `waveform_index` over `t` gets none

#### Scenario: Finalisation handoff
- **WHEN** a running cycle finishes, its chunks are joined into channel data, and its chunks are deleted
- **THEN** subsequent plot reads return the cycle's channel data with the same sample count and no duplicate points
