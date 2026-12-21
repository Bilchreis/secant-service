# Proposal

## Why

The SECoP spec says an AcquisitionChannel's `value` "MUST stay unchanged" outside an acquisition and holds the latest cycle's result. Its plots don't show whether the controller was acquiring, though, so a flat stretch of `value` might mean "nothing changed while acquiring" or "idle, holding the last result". The data to tell them apart is already recorded: the controller's `status` readings, which the acquisition recorder already uses to open and end cycles.

Shading the idle time across the whole plot, like the "Not recorded" regions, would read badly for single-shot controllers. One example is a mass spectrometer in single mode, where `go` gives a few seconds of BUSY, one spectrum, and then IDLE: shading would cover nearly the whole plot and compete with the recording-gap regions. This change marks the time the controller is acquiring instead, in a slim strip along the top of the plot.

## What Changes

- **An activity strip on plots of acquisition channels.** It is a slim band along the top edge of the plot area, filled while the channel's controller is acquiring, drawn as a lighter hatch while an acquisition is held, and empty while idle. It doesn't cover the data, sits clear of the recording-gap regions, and works in the light and dark themes.
- **States from the recorded controller status,** by the same rules the recorder uses to open and end cycles:
  - BUSY outside Preparing starts an acquisition;
  - Prepared after `hold` inside an acquisition is "held";
  - Preparing inside an acquisition (nodebook reloading its queue) stays acquiring;
  - any other state outside BUSY ends it.
- **Short acquisitions stay visible.** An acquisition narrower than the strip's minimum mark width is still drawn at that width, so single-shot acquisitions show as ticks at any zoom. Acquisitions too close together to tell apart are drawn as one run.
- **Hover on the strip describes the state.** It shows acquiring, held or idle, with the start, end (or "ongoing") and duration. An acquisition also shows how it ended (for example "ended in ERROR: overload"). A run shows how many acquisitions it holds. Hovering the plot outside the strip behaves exactly as today.
- **Live plots follow the controller.** A live strip extends an ongoing acquisition to the right edge and closes it when the status leaves BUSY, without reloading the plot.
- **Unknown time stays empty.** Inside a recording gap, and before the first status reading of the session, the strip shows no state.
- **Plots covered:**
  - time plots of a channel listed in a controller's `acquisition_channels`: its module plot (a system role's custom plot, such as the mass spectrometer's labelled heatmap, included), its `value` plotted on its own, in Value and Acquisition mode;
  - number lines, heatmaps and Lines mode;
  - the dashboard, the data browser and system-view module plots.

### Out of scope

- **The controller's own plots.** Its `status` plot already shows its state.
- **x–y plots, sparklines, `ArrayLatest` plots,** and system-view plots that combine several modules.
- **Channels listed by more than one controller.** They get no strip.
- **Checking the spec rule:** no warning when `value` changes while idle, and no hiding of such readings. They are drawn as recorded.
- **Changes to the recorder or the cycles it stores,** and to how lines break between cycles in Acquisition mode.
- **Export, and a switch to hide the strip.**
- **A database migration.**

## Capabilities

### New Capabilities

- `plot-acquisition-activity`: which plots show the activity strip, how the acquiring, held and idle states come from the controller's recorded status, how the strip is drawn at any zoom, its hover readout, and its live updates.

### Modified Capabilities

None. The cycle breaks in `acquisition-data-plotting` and the regions in `plot-recording-gaps` stay as they are. The new capability refers to both.

## Impact

- **Server:**
  - a new `PlotDB` module that derives activity intervals for a controller from its `status` readings over a window;
  - the time-plot builders and window replies put them on the option and on replies, next to `_gaps`;
  - the dashboard and system-view LiveViews pass the channel's controller to `HistoryDB`;
  - a live push when the controller's state changes, fed from the `PlotCache` reports the LiveViews already receive.
- **Chart hook:** a new `assets/js/charts/activity.mjs` with pure, node-tested functions that build the intervals into strip marks and the hover text, wired into `echarts_chart.js` and `live.js` on both patch paths.
- **Database:** no migration. A few small, indexed queries per covered plot load or reply (design.md, Query count).
