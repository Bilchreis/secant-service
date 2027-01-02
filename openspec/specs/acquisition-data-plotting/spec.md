# acquisition-data-plotting Specification

## Purpose
Uses recorded and in-progress SECoP acquisition channel data as a transparent data source across time-series and x–y plots in both live and historical views, with capability-aware defaults and toggling against the reduced parameter value.

## Requirements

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

### Requirement: Relative and absolute time channel timestamps
When converting a cycle's `t` channel samples to plot timestamps, the service SHALL infer whether the `t` channel holds relative offsets (seconds since acquisition start) or absolute Unix seconds. Relative offsets SHALL be added to the acquisition's start time (the positive acquisition ID, else `started_at`), and absolute timestamps SHALL be used directly.

#### Scenario: Relative time channel
- **WHEN** a cycle starts at Unix time 1 700 000 100.250 and its `t` channel holds `[0.0, 0.5, 1.0]`
- **THEN** the resulting sample timestamps are 1 700 000 100.250, 1 700 000 100.750, and 1 700 000 101.250

#### Scenario: Absolute Unix time channel
- **WHEN** a cycle starts at Unix time 1 700 000 100.250 and its `t` channel holds `[1 700 000 100.250, 1 700 000 100.750, 1 700 000 101.250]`
- **THEN** the resulting sample timestamps are 1 700 000 100.250, 1 700 000 100.750, and 1 700 000 101.250, without double-adding the start time

#### Scenario: Non-finite time samples
- **WHEN** a cycle's `t` channel contains a NaN sample at index `k`
- **THEN** sample `k` is omitted from plotted points while valid samples remain in order

### Requirement: Capability-aware default plot source
For a 1D recordable acquisition channel whose controller has a `t` channel, plots SHALL choose the default data source by capability and view mode. Incrementally fetched channels SHALL default to acquisition data in both live and historical views, while end-of-cycle channels SHALL plot `value` in live views and default to acquisition data in historical views; either SHALL fall back to `value` when no acquisition data exists yet.

#### Scenario: Incremental channel in live view with active run
- **WHEN** the user opens a live plot of an incrementally fetched acquisition channel that has recorded or in-progress chunks
- **THEN** the plot defaults to acquisition data

#### Scenario: End-of-cycle channel in live view
- **WHEN** the user opens a live plot of a channel that supports only end-of-cycle fetching
- **THEN** the plot shows the channel's `value` parameter readings during acquisition

#### Scenario: End-of-cycle channel in historical view
- **WHEN** the user opens the same channel in a historical view for a session with recorded cycles
- **THEN** the plot defaults to the recorded acquisition data

#### Scenario: No acquisition data yet
- **WHEN** a session has no recorded acquisition cycles or chunks for an acquisition channel yet
- **THEN** the plot falls back to showing the channel's `value` parameter readings

### Requirement: Acquisition and value source toggle
Wherever a plot supports acquisition data (incremental channels in live and historical views; end-of-cycle channels in historical views), the plot SHALL offer a control to switch between **Acquisition** and **Value** sources. Plots of non-acquisition parameters, multi-dimensional acquisition channels, or end-of-cycle channels in live views SHALL NOT show this control.

#### Scenario: Toggling an incremental channel in live view
- **WHEN** the user views a live plot of an incrementally fetched channel and switches the source from Acquisition to Value
- **THEN** the plot reloads and extends live using the channel's `value` parameter readings
- **AND WHEN** the user switches back to Acquisition
- **THEN** the plot returns to the channel's acquisition data

#### Scenario: Toggling an end-of-cycle channel in historical view
- **WHEN** the user views a historical plot of an end-of-cycle channel and switches from Acquisition to Value
- **THEN** the plot shows the recorded `value` parameter readings for the same session

#### Scenario: No toggle on live end-of-cycle plot
- **WHEN** the user opens a live plot of an end-of-cycle channel
- **THEN** no Acquisition / Value toggle is shown

### Requirement: Time-series acquisition plots with cycle breaks
When a time-series plot (in the live dashboard, session page, or system view plot widget) displays acquisition data, it SHALL draw only the channel's acquired samples over time and SHALL break the line between separate acquisition cycles rather than connecting across idle intervals or splicing `value` readings between cycles. Zooming, panning, time-range buttons, and the historical timeline cursor SHALL load acquisition samples covering the requested window.

#### Scenario: Idle gap between two cycles
- **WHEN** a session recorded cycle 1 from 10:00 to 10:05 and cycle 2 from 10:15 to 10:20, with `value` readings logged during the idle period 10:05–10:15
- **THEN** the acquisition-mode time-series plot draws cycle 1 and cycle 2 with a line break from 10:05 to 10:15 and does not draw the idle `value` readings

#### Scenario: Zooming into one cycle
- **WHEN** the user zooms a historical acquisition plot into a 10-second slice inside a cycle of 100 000 samples
- **THEN** the plot loads higher-resolution samples for that 10-second window

### Requirement: Live updates for incremental time-series plots
When a live time-series plot is in Acquisition mode for an incrementally fetched channel, it SHALL update automatically as new acquisition chunks are stored and as cycles open or finish, without requiring a page reload. If the plot fell back to Value before the first cycle started, starting an incremental acquisition SHALL make acquisition data available without losing the plot.

#### Scenario: Chunks arrive during a live run
- **WHEN** an incremental acquisition cycle is running and new chunks raise the cycle's stored sample count from 1 000 to 2 000
- **THEN** the open live Acquisition plot updates to show the samples up to 2 000

### Requirement: Acquisition-backed x–y plots
When an x–y plot widget's `x` and `y` quantities both resolve to the `value` parameter of one-dimensional recordable acquisition channels belonging to the same acquisition controller (which has a `t` channel), the widget SHALL support plotting paired `(x, y)` samples directly from acquisition data by sample index within each cycle. Series colouring, segment boundaries, time windows, and logarithmic axis filtering SHALL apply to acquisition-backed points as they do to parameter-backed points.

#### Scenario: Index-paired x–y acquisition plot
- **WHEN** an x–y plot has `x` = `potential` and `y` = `current`, both belonging to controller `queue`, and a cycle recorded `t = [0.0, 0.1, 0.2]`, `u = [0.1, 0.2, 0.3]`, `i = [1.0, 2.0, 3.0]`
- **THEN** in Acquisition mode the plot draws `(0.1, 1.0)`, `(0.2, 2.0)`, and `(0.3, 3.0)` paired by sample index

#### Scenario: Historical x–y plot follows chosen time
- **WHEN** a historical system view's timeline cursor is moved to a timestamp halfway through an acquisition cycle
- **THEN** the acquisition-backed x–y plot shows only the samples up to that timestamp

#### Scenario: Channels from different controllers stay on parameter readings
- **WHEN** an x–y plot pairs a channel of controller `A` against a regular module or a channel of controller `B`
- **THEN** it uses parameter readings as before and shows no Acquisition / Value toggle

### Requirement: Live updates for incremental x–y plots
When a live x–y plot is in Acquisition mode for an incrementally fetched controller, it SHALL refresh automatically as new chunks arrive and as cycles open or finalise, preserving the chart's current zoom and legend selection when refreshing an active view.

#### Scenario: Live incremental x–y plot grows with chunks
- **WHEN** a live system view displays an acquisition-backed x–y plot for an incremental controller and new chunks arrive
- **THEN** the x–y chart extends with the newly stored `(x, y)` points without losing the user's current legend selection

### Requirement: Bounded payload size on long acquisitions and many cycles
Acquisition plot queries SHALL thin returned points to a bounded budget per load regardless of whether a window covers one multi-million-sample cycle or hundreds of cycles over days or weeks. Whenever the requested resolution does not require full samples, finalised cycles SHALL read at most about 20 000 points per channel: the pre-thinned copies, or the samples themselves of a channel short enough to have no such copy.

#### Scenario: Overview of many cycles over days
- **WHEN** a week-long session holds 200 cycles of 100 000 samples each and the user opens the full-session acquisition plot
- **THEN** the plot returns thinned points within the chart's point budget without loading full raw binaries for every cycle

#### Scenario: Overview of many short cycles
- **WHEN** a session holds 300 cycles of 5 000 samples each and the user opens the full-session acquisition plot
- **THEN** the plot reads those samples in the same number of queries as thinned copies, and returns points within the chart's point budget
