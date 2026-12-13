# session-interval Specification

## Purpose
Lets the user pick the stretch of a recorded session to look at, a start and an end inside it, so a region of interest in a long experiment can be inspected at a useful resolution in the history view and the historical system view, and shared by its address.

## Requirements

### Requirement: The session interval
A recorded session viewed in the data browser's history view or a historical system view SHALL have an interval: a start and an end inside the session's timeline (as `system-view-history` defines it), the start before the end. Without a chosen interval it SHALL be the whole session.

#### Scenario: Nothing chosen
- **WHEN** the user opens `/browse/node/<uuid>?module=galvanostat` without an interval in the address
- **THEN** the interval is the whole session, and the plot shows the whole recording as before

#### Scenario: A chosen interval
- **WHEN** the user picks 15:40 to 16:00 in a session recorded from 15:25 to 16:12
- **THEN** the interval is 15:40 to 16:00

### Requirement: The session bar
The history view and the historical system view SHALL show a session bar. It SHALL span the whole session, hatch its recording gaps, mark the interval as a brush, and show the interval's start and end as date and time. On a system view it SHALL also mark the chosen time.

#### Scenario: Bar on a session with a gap
- **WHEN** a session was recorded 08:00–12:00 and 13:00–17:00 and the interval is 09:00–10:00
- **THEN** the bar runs from 08:00 to 17:00, hatches 12:00–13:00, and the brush covers 09:00–10:00

#### Scenario: Session without recording spans
- **WHEN** the history view shows a session that has no recording spans
- **THEN** it shows no session bar, keeps the plot's time range slider, and ignores an interval in the address

### Requirement: Brushing the interval
Dragging the brush SHALL move the interval and keep its width. Dragging either edge of the brush SHALL move that end. Clicking the bar outside the brush SHALL centre the interval there, keeping its width. The interval SHALL stay inside the session, and its edges SHALL stay grabbable at any width.

#### Scenario: Moving the brush
- **WHEN** the interval is 15:40–16:00 and the user drags the brush 10 minutes to the right
- **THEN** the interval is 15:50–16:10

#### Scenario: Against the end of the session
- **WHEN** the session ends at 16:12 and the user drags a 20-minute brush past the end
- **THEN** the interval is 15:52–16:12

#### Scenario: Clicking outside the brush
- **WHEN** the interval is 15:40–16:00 and the user clicks the bar at 15:30
- **THEN** the interval is 15:20–15:40, clamped to the session's start if needed

### Requirement: Date and time pickers
The session bar SHALL offer a date+time picker for the interval's start and one for its end, to the second, in the browser's time zone, limited to the session. A start entered at or after the end SHALL move the end to keep the interval's width, and an end entered at or before the start SHALL move the start likewise. An emptied or invalid entry SHALL leave the interval unchanged.

#### Scenario: Typing a start
- **WHEN** the interval is 15:40–16:00 and the user enters 15:45:30 as the start
- **THEN** the interval is 15:45:30–16:00

#### Scenario: Start after the end
- **WHEN** the interval is 15:40–16:00 and the user enters 16:05 as the start
- **THEN** the interval is 16:05–16:25, clamped into the session

#### Scenario: Pickers follow the brush
- **WHEN** the user drags the brush
- **THEN** both pickers show the new start and end

### Requirement: A typed time takes effect when it is done
An entry in a picker SHALL take effect when the user leaves the picker or presses Enter, not while it is typed, and the picker SHALL then show the interval as it became.

#### Scenario: Typing part by part
- **WHEN** the interval is 15:40–16:00 and the user types 16 as the start's hour, then 05 as its minutes, then presses Enter
- **THEN** the interval is 16:05–16:25, and nothing changed before Enter

#### Scenario: A clamped entry
- **WHEN** the session ends at 16:12, the interval is 15:40–16:00, and the user enters 16:05 as the start and leaves the picker
- **THEN** the start picker shows 15:52

### Requirement: Presets
The session bar SHALL offer the widths 10 min, 1 h, 6 h and 1 d, each only when shorter than the session, and "all", which makes the interval the whole session. On a system view a width SHALL centre on the chosen time. In the history view it SHALL keep the interval's centre, but from the whole session it SHALL end at the session's end. The result SHALL be kept inside the session.

#### Scenario: One hour around the cursor
- **WHEN** the cursor of a system view is at 10:00 and the user picks 1 h
- **THEN** the interval is 09:30–10:30

#### Scenario: First pick in the history view
- **WHEN** the history view of a session ending at 16:12 shows the whole session and the user picks 10 min
- **THEN** the interval is 16:02–16:12

#### Scenario: Short session
- **WHEN** the session is 47 minutes long
- **THEN** only 10 min and "all" are offered

### Requirement: The history view's plot follows the interval
In the history view, the time axis of the module plot, or of the plotted parameter, SHALL show the interval, with its readings in the detail a zoom gives. Zooming, panning or resetting the plot SHALL set the interval to the window it then shows, and the bar and pickers SHALL follow. The history view SHALL NOT offer the plot's time range slider while it shows the session bar.

#### Scenario: Picking an interval
- **WHEN** the user brushes 15:40–16:00 in the history view
- **THEN** the plot shows 15:40–16:00, with its readings loaded in detail as after a zoom

#### Scenario: Zooming the plot
- **WHEN** the user wheel-zooms the plot to 15:45–15:50
- **THEN** the brush covers 15:45–15:50 and the pickers show those times

#### Scenario: Resetting the plot
- **WHEN** the user resets the plot's zoom
- **THEN** the interval is the whole session

#### Scenario: Plot without a time axis
- **WHEN** the plotted parameter is drawn as an x–y plot, or as a long array's latest reading
- **THEN** the plot is drawn as before, and the interval stays as it was

### Requirement: The history view's plot spans the session
In the history view, the plot's time axis SHALL span the whole session, and any readings beyond it, so that an interval reaching past a module's readings is shown as it is, its stretch without readings empty.

#### Scenario: Interval past the readings
- **WHEN** a module's last reading is at 15:50, in a session ending at 16:12, and the interval is 16:02–16:12
- **THEN** the plot shows 16:02–16:12, without readings, and the bar and the address keep 16:02–16:12

#### Scenario: The whole session
- **WHEN** the interval is the whole session and a module recorded only from 10:00 in a session from 08:00
- **THEN** the plot's time axis starts at 08:00

### Requirement: The interval across modules
In the history view the interval SHALL stay the same when the user selects another module or plots another parameter of the same session, and the newly shown plot SHALL open at the interval.

#### Scenario: Clicking through modules
- **WHEN** the interval is 15:40–16:00 on `galvanostat` and the user selects `potentiostat`, then plots its `status`
- **THEN** each plot opens showing 15:40–16:00

#### Scenario: Another session
- **WHEN** the user opens another session in the data browser
- **THEN** its interval is that whole session

### Requirement: The interval in the address
A chosen interval SHALL be kept in the page address as `from` and `to` (ISO 8601), so opening the address shows the same interval. The address SHALL be updated when brushing, entering or zooming stops, without a browser history entry per step. An interval equal to the whole session SHALL leave `from` and `to` out.

#### Scenario: Sharing a region
- **WHEN** the user picks 15:40–16:00 on `galvanostat` and copies the address
- **THEN** opening it shows `galvanostat` with the interval 15:40–16:00

#### Scenario: Out of the session
- **WHEN** the address carries a `from` before the session's start or a `to` after its end
- **THEN** that end of the interval is the session's start or end

#### Scenario: Unreadable interval
- **WHEN** the address carries an unreadable `from` or `to`, only one of them, or a `from` not before the `to`
- **THEN** the interval is the whole session

### Requirement: The interval between the history view and system views
Links from a session's history view to its system views, and from a system view back to the history view, SHALL carry the interval. A page reloaded after new system definitions SHALL keep it.

#### Scenario: To the system view
- **WHEN** the interval is 15:40–16:00 in the history view and the user clicks "System view"
- **THEN** the system view opens with the interval 15:40–16:00

#### Scenario: Back to the history view
- **WHEN** the user changes the interval to 15:50–16:05 in the system view and follows its "Recording" link
- **THEN** the history view opens with the interval 15:50–16:05
