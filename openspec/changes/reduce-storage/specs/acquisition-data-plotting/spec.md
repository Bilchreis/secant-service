# Spec Delta

## MODIFIED Requirements

### Requirement: Bounded payload size on long acquisitions and many cycles
Acquisition plot queries SHALL thin returned points to a bounded budget per load regardless of whether a window covers one multi-million-sample cycle or hundreds of cycles over days or weeks. Whenever the requested resolution does not require full samples, finalised cycles SHALL read at most about 20 000 points per channel: the pre-thinned copies, or the samples themselves of a channel short enough to have no such copy.

#### Scenario: Overview of many cycles over days
- **WHEN** a week-long session holds 200 cycles of 100 000 samples each and the user opens the full-session acquisition plot
- **THEN** the plot returns thinned points within the chart's point budget without loading full raw binaries for every cycle

#### Scenario: Overview of many short cycles
- **WHEN** a session holds 300 cycles of 5 000 samples each and the user opens the full-session acquisition plot
- **THEN** the plot reads those samples in the same number of queries as thinned copies, and returns points within the chart's point budget
