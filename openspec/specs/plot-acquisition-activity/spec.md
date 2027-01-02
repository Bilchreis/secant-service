# plot-acquisition-activity Specification

## Purpose

Shows, on the time plots of an acquisition channel, when its AcquisitionController was acquiring, held or idle, so a reader can tell a held result (SECoP keeps a channel's `value` unchanged outside an acquisition) from readings taken while acquiring.

## Requirements

### Requirement: Plots with an activity strip
A plot SHALL show an activity strip when it plots one channel listed in exactly one AcquisitionController's `acquisition_channels`: the channel's module plot (a system role's custom plot of it included), or its `value` plotted on its own. It applies in Value and Acquisition mode, live and historical, as a number line, heatmap or Lines mode, in the dashboard, the session page and system-view module plots.

#### Scenario: Channel in Value mode
- **WHEN** the live dashboard plots channel `current`, listed by controller `ctrl`, in Value mode
- **THEN** the plot shows the activity strip of `ctrl`

#### Scenario: Channel in Acquisition mode
- **WHEN** a historical plot of `current` is in Acquisition mode
- **THEN** it shows the same strip, and its line still breaks between cycles as before

#### Scenario: Spectrum channel as a heatmap
- **WHEN** a mass spectrometer channel whose `value` is an array is plotted as a heatmap with its role's custom m/z axis labels
- **THEN** the heatmap shows the strip of its controller

#### Scenario: Plots without a strip
- **WHEN** the plotted module is the controller itself, a module no controller lists, or a channel listed by two controllers, or the plot is an x–y plot, a sparkline or a latest-reading array plot
- **THEN** no strip is shown, and the plot is drawn exactly as today

### Requirement: Activity states
The controller's state SHALL be derived from its recorded `status` readings, by the cycle start and end rules of `acquisition-recording`:
- *acquiring* from a reading that starts a cycle to the reading that ends it, including Preparing within it;
- *held* while a Prepared code inside such a cycle lasts;
- *idle* at any other time with a known status.

#### Scenario: Single-shot acquisition
- **WHEN** a mass spectrometer in single mode goes 100 IDLE → 300 BUSY at 10:00:00 → 100 IDLE at 10:00:04, then again from 10:01:00 to 10:01:04
- **THEN** it is acquiring from 10:00:00 to 10:00:04 and from 10:01:00 to 10:01:04, and idle around and between them

#### Scenario: hold and continue
- **WHEN** the controller goes BUSY at 10:00 → 150 PREPARED (after `hold`) at 10:05 → BUSY at 10:07 → 100 IDLE at 10:10
- **THEN** it is acquiring 10:00–10:05, held 10:05–10:07 and acquiring 10:07–10:10

#### Scenario: prepare before go
- **WHEN** the controller goes 100 IDLE → 340 PREPARING → 150 PREPARED, and stays there
- **THEN** it is idle all along

#### Scenario: Queue reload during an acquisition
- **WHEN** the controller goes BUSY → 340 PREPARING → BUSY within one acquisition
- **THEN** it is acquiring throughout

#### Scenario: Ends in ERROR
- **WHEN** an acquisition ends at 400 ERROR "overload"
- **THEN** the controller is idle from that reading on, and the acquisition's end status is 400 "overload"

#### Scenario: Hold ends in ERROR
- **WHEN** a held acquisition ends at 400 ERROR "interlock"
- **THEN** the hold's end status is 400 "interlock"

#### Scenario: Status sent only on change
- **WHEN** a node sends its status only when it changes, so the only readings of a 4-hour acquisition are 300 BUSY at 10:00 and 100 IDLE at 14:00
- **THEN** it is acquiring from 10:00 to 14:00, at any zoom

#### Scenario: Unreadable status reading
- **WHEN** a status reading's code is not a number
- **THEN** that reading leaves the state as it was

### Requirement: State at the start of a window
The state at the start of a plotted window SHALL follow from the status readings before it, not only from those inside it. A held state that started before the window SHALL still show as held.

#### Scenario: Window starting mid-acquisition
- **WHEN** a history plot is zoomed to 10:30–10:40 inside an acquisition that runs from 10:00 to 11:00, and no status reading lies in the window
- **THEN** the whole strip shows acquiring

#### Scenario: Window starting in a hold
- **WHEN** the window starts during a hold that began before it
- **THEN** the strip shows held from the window's start until the hold ends

#### Scenario: Gap before the window
- **WHEN** the last status reading before the window lies before a recording gap that ends inside or before the window
- **THEN** the state before the first status reading after that gap is unknown, not carried across the gap

### Requirement: True start and end of a state cut by the window
A state that began before the plotted window or lasts past it SHALL be described with its true start and end, not the window's edges or the readings next to them. A state SHALL count as ongoing only when it lasts to the end of the recorded data.

#### Scenario: Zoomed into a finished acquisition
- **WHEN** a history plot is zoomed to 10:30–10:40 inside an acquisition that ran from 10:00 to 11:00 on a node sending its status every second
- **THEN** hovering the strip shows 10:00 → 11:00 and 1 h, not "ongoing"

### Requirement: Unknown time
The strip SHALL show no state for time in a recording gap of the session (see `plot-recording-gaps`), or before the session's first status reading of the controller. An acquisition or hold whose session stopped being recorded SHALL end at the start of that gap. After the gap, the state SHALL resume from the first status reading recorded after it.

#### Scenario: Disconnect during an acquisition
- **WHEN** the node disconnects at 10:05 during an acquisition and reconnects at 10:12 with the controller IDLE
- **THEN** the strip shows acquiring until 10:05, nothing from 10:05 to 10:12, and idle from 10:12

#### Scenario: Reconnect with the status unchanged
- **WHEN** a node disconnects while acquiring and reconnects still reporting 300 BUSY
- **THEN** the strip shows acquiring again from the first status reading after the reconnect

### Requirement: The strip
The strip SHALL be a slim band along the top edge of the plot area, inside it. It SHALL be filled where the controller is acquiring, hatched in a lighter tone where it is held, and empty where it is idle or unknown. It SHALL NOT cover the data or the time axis, SHALL be clipped to the plot area, SHALL stay readable in the light and dark themes, and SHALL NOT appear in the legend.

#### Scenario: Strip next to a recording gap
- **WHEN** a plot shows a recording-gap region and acquisitions on either side of it
- **THEN** the strip and the region are both visible, and neither hides the other

#### Scenario: Legend
- **WHEN** a plot with a strip is shown
- **THEN** its legend lists the same entries as before

### Requirement: Short acquisitions stay visible
An acquiring or held interval narrower than a minimum mark width SHALL be drawn at that width, at any zoom. Intervals separated by less than that width SHALL be merged: drawn as one.

#### Scenario: Single shots over a day
- **WHEN** a plot shows one day in which a single-shot controller acquired for 4 s every 10 minutes
- **THEN** the strip shows 144 separate ticks

#### Scenario: Single shots over a month
- **WHEN** the same controller is plotted over 30 days, so that neighbouring acquisitions are closer than the minimum mark width
- **THEN** the strip shows merged acquisitions, not a tick per acquisition, and zooming in separates them again

### Requirement: Hovering the strip describes the state
With the pointer over the strip, the plot SHALL show a readout instead of the readings, containing:
- the state;
- its start;
- its end, or "ongoing";
- its duration;
- for an ended acquisition or hold, its end status when it is not IDLE;
- for merged acquisitions, their number and their total duration, where they are known.

Hovering the plot outside the strip SHALL behave exactly as without a strip.

#### Scenario: Pointer over an acquisition
- **WHEN** the pointer is over the strip at a 10:00:00–10:00:04 acquisition that ended in IDLE
- **THEN** the readout shows "Acquiring", 10:00:00 → 10:00:04 and 4 s

#### Scenario: Acquisition that ended in an error
- **WHEN** the pointer is over the strip at an acquisition that ended at 400 ERROR "overload"
- **THEN** the readout also shows "ended in ERROR: overload"

#### Scenario: Pointer over idle time
- **WHEN** the pointer is over the empty strip between two acquisitions
- **THEN** the readout shows "Idle" with the start, end and duration of that idle time

#### Scenario: Pointer over merged acquisitions
- **WHEN** the pointer is over 12 merged acquisitions at a 30-day zoom
- **THEN** the readout shows 12 acquisitions, the start of the first and the end of the last, and the total duration of the 12 acquisitions

#### Scenario: Pointer below the strip
- **WHEN** the pointer moves from the strip down to the readings
- **THEN** the plot's usual tooltip is shown again, unchanged

### Requirement: Strip in every load of a plot
Every load of a covered plot SHALL carry the activity for the time it shows: the first load, a zoomed or panned window, a reloaded overview, a widened live range, and the historical timeline cursor.

#### Scenario: Zooming in
- **WHEN** the user zooms a 30-day history plot into one hour
- **THEN** the strip shows the acquisitions of that hour, each separately

#### Scenario: Zooming in on a channel with few readings
- **WHEN** a single-shot channel has one `value` reading per hour over 30 days, so its readings are not thinned, and the user zooms into one hour
- **THEN** the strip shows that hour's acquisitions separately, although the readings needed no new load

### Requirement: Live strip follows the controller
A live plot's strip SHALL update within the next plot update when the controller's status changes, without reloading the plot. An ongoing acquisition or hold SHALL run from its start to the right edge of the plot area, and SHALL keep reaching it as the plot moves on, including while no readings arrive.

#### Scenario: Plot opened right after go
- **WHEN** a live plot is opened a second after `go`, before the BUSY reading is written to the database
- **THEN** the strip shows the acquisition from its BUSY reading

#### Scenario: go while watched
- **WHEN** a live plot is open and the controller goes from IDLE to BUSY
- **THEN** within the next plot update the strip fills from the BUSY reading to the right edge, and still reaches the right edge a minute later

#### Scenario: Acquisition ends while watched
- **WHEN** the controller then goes back to IDLE
- **THEN** the filled part ends at the IDLE reading

#### Scenario: Node disconnects while acquiring
- **WHEN** the node disconnects during an ongoing acquisition on a live plot
- **THEN** the filled part ends at the disconnect, also on a plot in Acquisition mode

### Requirement: Readings drawn as recorded
The strip SHALL NOT change how a plot's readings, lines, breaks, envelopes or heatmap rows are drawn. Readings whose `value` changes while the controller is idle SHALL be drawn like any other reading.

#### Scenario: Value changes while idle
- **WHEN** a channel's `value` changes at 10:30, while its controller is idle
- **THEN** the reading is drawn at 10:30 as before, and the strip shows idle there
