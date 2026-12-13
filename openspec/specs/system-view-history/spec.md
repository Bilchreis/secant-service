# system-view-history Specification

## Purpose

Shows a system view as it was at any moment of a recorded session. A timeline covers the session and its recording gaps, and can be scrubbed or played back, so the system's past states can be inspected, compared and shared.

## Requirements

### Requirement: The historical view
A system with a view SHALL open in a historical view addressed by its session's uuid and its local name, for any session the data browser can open, including one still recording. Matching SHALL use the session's stored description. The view SHALL render the view's body read-only.

#### Scenario: Opening a recorded session
- **WHEN** the user opens `/browse/node/<uuid>/systems/mag5t_x` for an archived session in which `mag5t_x` matches the `PowerSupply` view
- **THEN** the page shows the `PowerSupply` view's body for that session, with every writing widget disabled

#### Scenario: Session without the system
- **WHEN** the uuid names no session, or the session declares no `mag5t_x`, or `mag5t_x` has no view
- **THEN** the page says so and links back to the session in the data browser

### Requirement: State at a chosen time
For a chosen time, every parameter the view reads SHALL show its last reading of the session at or before that time. A parameter with no reading by then SHALL show as having no value. Readings after the chosen time SHALL NOT be shown.

#### Scenario: Value set before
- **WHEN** `magcur_x`'s `target` was recorded as 2.0 at 10:00 and 3.0 at 10:05, and the chosen time is 10:03
- **THEN** the view shows `target` 2.0

#### Scenario: Nothing recorded yet
- **WHEN** the chosen time lies before the first reading of `voltage_limit`
- **THEN** `voltage_limit` shows as having no value

#### Scenario: Reading stamped before recording started
- **WHEN** the node reported `target` with a time stamp 2 minutes before the session's first recording span began, and the chosen time is the start of the timeline
- **THEN** the view shows that `target`

#### Scenario: Sub-millisecond time stamps
- **WHEN** a reading has the time stamp 10:00:00.0005 and the chosen time is 10:00:00.000
- **THEN** the view shows that reading

### Requirement: The session's timeline
The historical view SHALL show a timeline from the start of the session's first recording span (or its first reading, when it has no spans) to the later of its recording's end and its last reading. For a session still recording, the recording's end SHALL be the moment the page was opened. The timeline SHALL mark the recording gaps, show the chosen time as date and time, and place a cursor at it.

#### Scenario: Session with a gap
- **WHEN** a session was recorded from 08:00 to 12:00 and from 13:00 to 17:00
- **THEN** the timeline runs from 08:00 to 17:00 and marks 12:00–13:00 as a gap

#### Scenario: Session still recording
- **WHEN** the historical view of a session that is still recording is opened at 15:00
- **THEN** the timeline ends at 15:00, and reloading the page later extends it

#### Scenario: Old time stamp
- **WHEN** the node reported a parameter with a time stamp from a month before the session
- **THEN** the timeline still starts at the session's first recording, and the parameter shows that reading from the start

#### Scenario: Nothing recorded
- **WHEN** a session has neither recording spans nor readings of the view's parameters
- **THEN** the page says that nothing was recorded and shows no timeline

### Requirement: The chosen time when none is given
Without a time in the address, the historical view SHALL show the session's latest recorded state, with the cursor at the end of the timeline. The latest state SHALL include the newest reading of every parameter, whatever its time stamp.

#### Scenario: Opening without a time
- **WHEN** the historical view of an archived session is opened without `at`
- **THEN** the cursor is at the end of the timeline and the view shows the last readings

#### Scenario: Node clock ahead
- **WHEN** the node's clock ran 5 minutes ahead of the server's, and the view is opened without `at`
- **THEN** the view shows each parameter's newest reading

### Requirement: A time inside a gap
When the chosen time lies in a recording gap, the view SHALL show each parameter's last reading at or before that time, as everywhere else, and SHALL mark the state as not recorded at that time.

#### Scenario: Cursor in a gap
- **WHEN** the cursor is at 12:30 in the session above
- **THEN** the view shows the readings as of 12:00 and says the node was not recorded at 12:30

### Requirement: Scrubbing
Dragging or clicking the detail track, or using the keyboard on it, SHALL change the chosen time within the session interval. Keyboard steps SHALL be fractions of the interval's width. The view SHALL follow the cursor while it moves, also when reading a state takes longer than the cursor's steps. It MAY skip intermediate times, but once the cursor stops, the view SHALL show the state at the cursor's time.

#### Scenario: Fast drag over a long session
- **WHEN** the user drags the cursor across a three-week session in a second and releases it
- **THEN** the view shows the state at the release time, and no state of an earlier cursor position replaces it afterwards

#### Scenario: Slow reads while dragging
- **WHEN** reading a state takes 300 ms and the user drags the cursor for 2 s
- **THEN** the view shows several intermediate states during the drag, and the state at the release time at the end

#### Scenario: Fine steps in a short interval
- **WHEN** the session is three weeks long, the interval is 20 minutes wide, and the user presses the right arrow key on the detail track
- **THEN** the cursor moves 6 seconds

### Requirement: Playback
The historical view SHALL play the session forward from the chosen time at 1×, 10×, 60× or 600× real time, updating the view as it goes, also when reading a state is slower than playback advances. Playback SHALL jump over recording gaps, including several in one step, and SHALL stop at the end of the timeline. Scrubbing during playback SHALL continue playback from the new time.

#### Scenario: Playing at 60×
- **WHEN** the user starts playback at 10:00 at 60×
- **THEN** after 10 s the cursor is at about 10:10, and the view shows the state at that time

#### Scenario: Playing into a gap
- **WHEN** playback reaches 12:00 in the session above
- **THEN** it continues at 13:00

#### Scenario: Slow reads while playing
- **WHEN** reading a state takes 600 ms during playback at 60×
- **THEN** the cursor and the view keep advancing, at a lower frame rate

#### Scenario: End of the session
- **WHEN** playback reaches the end of the timeline
- **THEN** it stops with the cursor at the end

### Requirement: Plots follow the chosen time
A plot in a historical view SHALL mark the chosen time with a line, and SHALL show a window of time centred on it, kept inside the session. The window SHALL be 20 minutes wide until the user zooms the plot, and SHALL keep the width the user zoomed to from then on. While scrubbing or playing, the line and the window SHALL move with each shown state, and the window SHALL show the readings in it as it does after a zoom. Plots outside historical views SHALL show no such line.

#### Scenario: Opening at a time
- **WHEN** a historical view of a 7-hour session is opened at 02:00
- **THEN** its plot marks 02:00 and shows 01:50 to 02:10

#### Scenario: Zoomed, then scrubbed
- **WHEN** the user zooms the plot to a 1-hour window and then moves the cursor
- **THEN** the plot shows a 1-hour window centred on the new time

#### Scenario: Near the end of the session
- **WHEN** the cursor is 2 minutes before the session's end
- **THEN** the window ends at the session's end, keeps its width, and the line is 2 minutes before it

#### Scenario: Session shorter than the window
- **WHEN** the session is 10 minutes long
- **THEN** the plot shows the whole session and only the line moves

#### Scenario: Playing at 60×
- **WHEN** playback runs at 60×
- **THEN** the window pans with the cursor, and its readings load as it moves

#### Scenario: Live view
- **WHEN** a plot is shown in a live system view or in the data browser
- **THEN** it has no time line and does not follow any cursor

### Requirement: The time in the address
The chosen time SHALL be kept in the page address, so that opening the address shows the same state. The address SHALL be updated when scrubbing stops or playback stops, without adding a browser history entry for each step. The session interval SHALL be kept in the same address (`session-interval`).

#### Scenario: Sharing a moment
- **WHEN** the user stops the cursor at 10:03:12 and copies the address
- **THEN** opening the address shows the cursor at 10:03:12 and the state at that time

#### Scenario: Time outside the session
- **WHEN** the address carries a time before the session's start or after its end, or one that cannot be read
- **THEN** the cursor is put at the nearest end of the timeline, or at the end for an unreadable time

#### Scenario: Time outside the interval
- **WHEN** the address carries the interval 15:40–16:00 and the time 16:05
- **THEN** the cursor is put at 16:00

#### Scenario: Interval without a time
- **WHEN** the address carries the interval 15:40–16:00 and no time
- **THEN** the cursor is put at 16:00 and the view shows the state at that time

### Requirement: Responsive on long sessions
Reading the state at a chosen time SHALL NOT read the session's history up to that time. On a session of 21 days of compressed readings, the state of 30 parameters at a time on day 20 SHALL be read in under 100 ms, including parameters that last changed on day 1.

#### Scenario: Weeks-long session
- **WHEN** a view reading 30 parameters, 5 of which last changed on day 1, is set to a time on day 20 of a 21-day compressed session
- **THEN** its state is read in under 100 ms, without a sequential scan of the readings

### Requirement: The timeline's detail track
The historical view SHALL show the whole timeline in its session bar (`session-interval`), and below it a detail track spanning the session interval, on which the timeline's gaps, chosen time and cursor are shown.

#### Scenario: Detail track of an interval
- **WHEN** the session runs 08:00–17:00 and the interval is 11:30–12:30
- **THEN** the detail track runs from 11:30 to 12:30 and marks 12:00–12:30 as a gap, while the session bar shows 08:00–17:00

#### Scenario: Whole session
- **WHEN** no interval is chosen
- **THEN** the detail track spans the whole session, as the timeline did before

### Requirement: Playback moves the interval
When playback carries the cursor past the session interval's end, the interval SHALL move to start at the cursor, keeping its width, inside the session.

#### Scenario: Playing past the interval
- **WHEN** the interval is 10:00–10:20 and playback carries the cursor to 10:20:05
- **THEN** the interval becomes 10:20:05–10:40:05, and the cursor stays on the detail track

#### Scenario: Playing from the interval's end
- **WHEN** the cursor is at the end of the interval, before the end of the session, and the user presses Play
- **THEN** playback starts at the cursor, not at the session's start

### Requirement: The cursor stays in the interval
The chosen time SHALL always lie inside the session interval. When the user moves the interval so that it no longer holds the chosen time, the chosen time SHALL move to the interval's nearest end, and the view SHALL follow as it does while scrubbing.

#### Scenario: Brushing away from the cursor
- **WHEN** the cursor is at 15:45 and the user drags the brush to 16:00–16:10
- **THEN** the cursor moves to 16:00 and the view shows the state at 16:00

#### Scenario: Cursor inside the new interval
- **WHEN** the cursor is at 15:45 and the user picks the 1 h preset
- **THEN** the interval is 15:15–16:15, and the cursor stays at 15:45
