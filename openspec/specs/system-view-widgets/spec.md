# system-view-widgets Specification

## Purpose

Gives the bodies of system views a set of widgets: show, plot and write a system's parameters, down to single members of structured values, as HTML or as SVG elements. The same body renders the live state and a recorded state.

## Requirements

### Requirement: Widgets address a role, a parameter and a member path
Value, status and writing widgets SHALL name a role of the view, one of the parameters the view declares for that role, and optionally a member path, and SHALL read only declared parameters. Command widgets SHALL name a role and a command the view declares for it. The plot widget SHALL name only a role, and shows that role's module plot with its own parameters. A path SHALL step into struct members by name, and into tuple and array elements by index.

#### Scenario: Struct member
- **WHEN** a widget names role `manifold`, parameter `value` and path `valves.v3`, and the latest `value` is `{"valves": {"v1": false, "v3": true}, "pressure": 1.2}`
- **THEN** the widget reads `true`

#### Scenario: Array element
- **WHEN** a widget names path `composition.2` and `composition` is `[70, 20, 10]`
- **THEN** the widget reads `10`

### Requirement: Values that cannot be read
A widget whose role, parameter or path does not resolve, or whose path does not fit the value's shape, SHALL show itself as missing and SHALL NOT fail the view, except that a widget of an absent optional role SHALL be shown as a part that is not there. A parameter the view does not declare SHALL be treated as missing.

#### Scenario: Optional role absent
- **WHEN** a widget names optional role `power` and the system maps no `power`
- **THEN** the widget is shown faintly, as a part that is not there, and the rest of the view renders

#### Scenario: Path into a number
- **WHEN** a widget names path `valves.v3` and the latest `value` is the number 5
- **THEN** the widget is shown as missing

### Requirement: Parts of absent devices
The widget kit SHALL let a body ask whether a role resolved on the node (`present?/2`), so that a synoptic view can leave out the part of a device that is not there instead of showing its widgets as missing. A view whose device roles are all optional SHALL match a system that has none, some or all of them.

#### Scenario: Gas analysis without an FTIR
- **WHEN** a view declares the roles of a mass spectrometer, a micro GC and an FTIR as optional, and the node's gas analysis system maps no FTIR
- **THEN** the view matches, and draws the parts of the mass spectrometer and the micro GC only

#### Scenario: No device at all
- **WHEN** the same system maps none of the three
- **THEN** the view still matches, and its body can say that no device is there

### Requirement: Value display
A value widget SHALL show the value with its unit, formatted from the parameter's datainfo (or the member's datainfo along the path) as the dashboard formats values. It SHALL show an error the node reported for the parameter instead of the value, and a placeholder when there is no value yet.

#### Scenario: Member with unit
- **WHEN** a value widget shows `value.pressure`, declared as a double with unit `mbar`, with the value 1.2
- **THEN** it shows `1.2 mbar`

#### Scenario: Error reading
- **WHEN** the node reports an error for the parameter
- **THEN** the widget shows the error class and message

### Requirement: Status display
A status widget SHALL show a role's module status as the dashboard's status indicator does: its state colour and text.

#### Scenario: Busy module
- **WHEN** `magcur_x` reports status `300, "ramping"`
- **THEN** the status widget shows busy and `ramping`

### Requirement: Writing widgets
An input, a toggle and a choice widget SHALL write the value of their parameter or member. An input SHALL accept the type of its target. A toggle SHALL switch a bool or a two-member enum. A choice SHALL offer an enum's members. A command widget SHALL run a command its view declares for the role, with an argument when the command takes one.

#### Scenario: Toggling a valve
- **WHEN** the user clicks the toggle of member `v3` of parameter `valves`, currently `false`, in a live view
- **THEN** the service sends a change of `valves` that sets `v3` to `true`

#### Scenario: Running a command
- **WHEN** the user clicks a command widget for `stop` of `magcur_x`
- **THEN** the service sends `do magcur_x:stop`

### Requirement: Writes are limited to what the view offers
The service SHALL refuse, without sending anything, a write or command from the page unless the view declares the parameter or command for that role, the member path fits the parameter's datainfo, the parameter is not read-only, and the page shows the current session of the role's node while that node is connected. This SHALL hold for any event the browser sends, not only for those its widgets produce.

#### Scenario: Forged write to a read-only parameter
- **WHEN** the browser sends a write event for read-only `status`, or for a parameter or command the view does not declare
- **THEN** nothing is sent to the node

#### Scenario: Stale page after a reconnect
- **WHEN** the node reconnected with a new session and a write arrives before the page has re-matched
- **THEN** nothing is sent to the node

#### Scenario: Another node of the system is connected
- **WHEN** a write event names a role of a disconnected node, while another node of the same distributed system is connected
- **THEN** nothing is sent to either node

### Requirement: Writes are validated before sending
A write SHALL be validated against the target's datainfo before it is sent, and an invalid value SHALL NOT be sent. When a member write sends the whole value, the whole value SHALL be validated. A command argument SHALL be validated against the command's argument datainfo. The widget SHALL show the validation error.

#### Scenario: Out of range
- **WHEN** the user enters 120 in an input for a member declared with maximum 100
- **THEN** nothing is sent and the input shows that the value exceeds the maximum

#### Scenario: Invalid sibling in the latest value
- **WHEN** a member write must send the whole value, and the current value read from the node has a sibling member outside its declared range
- **THEN** nothing is sent and the widget says that the current value is invalid

#### Scenario: Command argument with a line break
- **WHEN** a command takes a string argument and the browser sends `"a\nchange other:target 5"`
- **THEN** at most the command with that string as its JSON-encoded argument is sent, and no second request reaches the node

### Requirement: Writing a single member
When a write targets a member, the service SHALL send only the member's branch if, at every struct level along the path, the datainfo lists every sibling member as optional. Otherwise it SHALL read the parameter's current value from the node and send that value with the member replaced. A path through a tuple or array element SHALL always send the whole value.

#### Scenario: Other members optional
- **WHEN** parameter `valves` is a struct whose datainfo lists all members as optional, and the user toggles member `v3`
- **THEN** the change of `valves` sends `{"v3": true}` with no other valve

#### Scenario: Other members required
- **WHEN** parameter `valves` has no optional members, the node reports its current value as `{"v1": false, "v2": true, "v3": false}`, and the user toggles member `v3`
- **THEN** the change of `valves` sends `{"v1": false, "v2": true, "v3": true}`

#### Scenario: Nested member
- **WHEN** parameter `value` is `{"valves": {...}, "pressure": 1.2}`, `pressure` is not optional, and the user toggles `valves.v3`
- **THEN** the change of `value` sends the whole current value, read from the node, with `valves.v3` replaced

#### Scenario: No latest value
- **WHEN** a member write needs the whole value and the node does not answer the read, or answers with an error
- **THEN** nothing is sent and the widget says that the current value is unknown

### Requirement: Feedback on writes
A writing widget SHALL show while its write is pending, and then whether the node accepted it or the error it replied with. While one write of a parameter is pending, further writes of that parameter from the same page SHALL be refused, until the node has replied or the request has failed or timed out. Text typed into an input SHALL survive live updates of the view.

#### Scenario: Node rejects
- **WHEN** the node replies to a change with an error
- **THEN** the widget shows the error, and the shown value stays the value the node reports

#### Scenario: Double click
- **WHEN** the user toggles a valve twice before the first change is answered
- **THEN** only the first change is sent

#### Scenario: Typing during updates
- **WHEN** the user types a setpoint and moves to the Set button while the view's values update
- **THEN** the typed text is still in the field when the button is clicked

### Requirement: When writing is disabled
Writing and command widgets SHALL be disabled in a historical view, while the node of the widget's role is disconnected, and for read-only parameters. A disabled widget SHALL still show its value.

#### Scenario: Read-only parameter
- **WHEN** a toggle names a read-only parameter
- **THEN** it shows the value and cannot be clicked

#### Scenario: One of two nodes disconnected
- **WHEN** node B of a distributed system disconnects and node A stays connected
- **THEN** the writing widgets of node B's roles are disabled, and those of node A's roles still work

### Requirement: SVG widgets
A body SHALL be able to place values and states in an SVG drawing: a text element that shows a value as the value widget does, and a group whose state follows a value (bool, enum member or status) and can be styled per state. When that group names a writable bool or two-member enum in a live view, clicking it SHALL toggle it as a toggle widget does.

#### Scenario: Valve in a diagram
- **WHEN** a body draws valve `v3` as an SVG group bound to `value.valves.v3`, and `v3` is `true`
- **THEN** the group carries the open state, and clicking it in the live view closes the valve

### Requirement: Plot widget
A plot widget SHALL show a role's module plot as the session page shows it: the role's custom plot when its role definition gives one, otherwise the generic module plot. When the role resolves to a one-dimensional recordable acquisition channel whose controller has a time channel, the plot widget SHALL support acquisition data and the Acquisition / Value source toggle according to the channel's fetch capability and view mode (incremental channels in live and historical views; end-of-cycle channels in historical views), defaulting to acquisition data when available and falling back to parameter readings otherwise. It SHALL extend live in a live view, breaking its lines at recording gaps (or between acquisition cycles in Acquisition mode) as the dashboard does, and show the session's history in a historical view.

#### Scenario: Live plot in a view
- **WHEN** a view has a plot widget for role `current` and `magcur_x` reports new values
- **THEN** the plot extends with them

#### Scenario: Live incremental acquisition plot widget
- **WHEN** a live view has a plot widget for an incrementally fetched acquisition channel and a cycle is running
- **THEN** the plot defaults to acquisition data, updates as new chunks are stored, and allows toggling to the channel's reduced `value` parameter

#### Scenario: Historical end-of-cycle acquisition plot widget
- **WHEN** a historical view has a plot widget for an end-of-cycle acquisition channel in a session with recorded cycles
- **THEN** the plot defaults to acquisition data, follows the timeline cursor, and allows toggling to the recorded `value` parameter

### Requirement: One body for live and recorded state
A view body SHALL receive every value it shows through its assigns, in the same shape whether the values are live or recorded, together with whether it is live or historical. Struct members SHALL be read the same way from live and recorded values.

#### Scenario: Same body in history
- **WHEN** a body that shows `value.valves.v3` renders a recorded state
- **THEN** it shows the recorded member with no change to the body

### Requirement: Untrusted text
Text from the node, such as values, enum names, error messages and descriptions, SHALL be rendered as text, never as markup, in HTML and SVG widgets.

#### Scenario: Markup in a string value
- **WHEN** a string parameter's value is `<b>x</b>`
- **THEN** the widget shows the characters `<b>x</b>`

### Requirement: Commands run by a view's own component
A component that a view body renders SHALL be able to run a command with an argument it built. The service SHALL treat such a run as it treats a command widget's: refused without sending anything unless the view declares the command for the role and the page shows the current session of the role's node while that node is connected, the argument validated against the command's argument datainfo, and at most one run of a command pending per page.

#### Scenario: A component runs a declared command
- **WHEN** a view's component runs `_move` of role `queue` with the argument `{"ids": ["a"], "position": 0}` in a live view
- **THEN** the service sends `do <module>:_move` with that argument

#### Scenario: A command the view does not declare
- **WHEN** a view's component runs a command the view does not declare for that role
- **THEN** nothing is sent to the node

#### Scenario: Invalid argument
- **WHEN** a view's component runs a command with an argument that does not fit the command's argument datainfo
- **THEN** nothing is sent, and the validation error is available to the component

#### Scenario: Historical view
- **WHEN** a view's component runs a command while its body is rendered in a historical view
- **THEN** nothing is sent to the node and nothing fails

#### Scenario: Node disconnected
- **WHEN** a view's component runs a command while the node of the command's role is disconnected
- **THEN** nothing is sent to the node

### Requirement: Feedback for commands run by a component
For a command run by a view's component the service SHALL make available to the body and its components that the run is pending, and then whether the node accepted it or the error it replied with, in the same place and form as for a command widget of that role and command. A command widget for the same role and command on the page SHALL show the same state.

#### Scenario: The node refuses
- **WHEN** the node replies to a command run by a component with an error
- **THEN** the component's next render can show that error

#### Scenario: Second run while one is pending
- **WHEN** a component runs a command again before the first run is answered
- **THEN** only the first run is sent

### Requirement: X–y plot widget
An x–y plot widget SHALL name an `x` quantity and a `y` quantity, and SHALL plot `y` against `x`. Its axes SHALL be labelled with each quantity's module name (and member path, when given) and unit. It SHALL load the readings itself, so the view need not declare the parameters.

#### Scenario: Current against potential
- **WHEN** a view has an x–y plot with `x` = `potential` and `y` = `current`, and both modules recorded a value at each of the times t1, t2 and t3
- **THEN** the plot shows the three points (potential, current), joined in time order

### Requirement: Quantities of an x–y plot
A quantity of an x–y plot widget SHALL be a role, optionally with one of the role's parameters (default `value`) and a member path, addressed as the other widgets address values. `x` and `y` SHALL lead to a number, and MAY be two members of one parameter. When `x` or `y` is missing or does not lead to a number, the widget SHALL show that it has no plot, and the view SHALL render.

#### Scenario: Two members of one struct
- **WHEN** `x` is role `magnetometer`, parameter `value`, path `field`, and `y` is the same parameter with path `moment`, and `value` read `{"field": 0.1, "moment": 2.0}` and then `{"field": 0.2, "moment": 3.5}`
- **THEN** the plot shows the points (0.1, 2.0) and (0.2, 3.5)

#### Scenario: Against a setpoint
- **WHEN** `x` is role `heater` with parameter `target`
- **THEN** the plot uses the readings of `target`, and its x axis is labelled with the module's name and the unit of `target`

#### Scenario: Path to a string
- **WHEN** `y`'s path leads to a string member
- **THEN** the widget shows that it has no plot, and the view renders

### Requirement: Pairing of x–y readings
An x–y plot widget SHALL pair readings in one of two modes, chosen by the view:
- **exact** (the default): a reading of `y` SHALL pair with the reading of `x` that has the same timestamp;
- **as-of with a tolerance**: a reading of `y` SHALL pair with the latest reading of `x` at or before it, if that reading is no older than the tolerance.

A reading of `y` without a partner SHALL be left out. When nothing pairs, the widget SHALL show that there are no paired readings, and the view SHALL render.

#### Scenario: A reading without an exact partner
- **WHEN** the plot pairs exactly and `y` recorded a value at a time at which `x` recorded none
- **THEN** that reading is not plotted

#### Scenario: Nothing to pair
- **WHEN** the plot pairs exactly and no reading of `x` has the timestamp of a reading of `y`
- **THEN** the widget shows that there are no paired readings, and the view renders

#### Scenario: Quantities polled separately
- **WHEN** the plot pairs as-of with a tolerance of 5 s, `temperature` (x) read 10.0 K at t0 and 10.5 K at t0 + 3 s, and `resistance` (y) read 120 Ω at t0 + 1 s and 118 Ω at t0 + 4 s
- **THEN** the plot shows the points (10.0, 120) and (10.5, 118)

#### Scenario: Partner too old
- **WHEN** the plot pairs as-of with a tolerance of 5 s and the latest reading of `x` before a reading of `y` is 8 s older
- **THEN** that reading of `y` is not plotted

### Requirement: Series of an x–y plot
An x–y plot widget MAY name a `series` quantity. Each point SHALL then belong to the series given by the latest value of `series` at or before the point's time. Each series SHALL be drawn as its own line, named in a legend by the module's name and that value; an enum value SHALL be named by its member. Without a `series` quantity all points SHALL form one line.

#### Scenario: One line per cycle
- **WHEN** `series` is `cycle`, and `cycle` read 0 until time t5 and 1 from then on
- **THEN** points before t5 form the line "cycle 0" and points from t5 on form the line "cycle 1", in two colours

#### Scenario: Enum series
- **WHEN** `series` is an enum `direction` with members `up` = 0 and `down` = 1, and it read 1 at a point's time
- **THEN** the point belongs to the line named "direction down"

### Requirement: Series colours of an x–y plot
The latest 12 series of an x–y plot SHALL each have their own colour and legend entry. Older series SHALL be drawn in one muted colour without a legend entry.

#### Scenario: Many cycles
- **WHEN** the plot holds 30 cycles
- **THEN** the latest 12 have their own colours and legend entries, and the 18 before them are drawn in one muted colour without legend entries

### Requirement: Segment and window of an x–y plot
An x–y plot widget MAY name a `segment` quantity. It SHALL then show only the points from the latest change of the `segment` value (at or before the end of what it shows) onwards, and SHALL start empty again when that value changes. An empty value (an empty string, or none) SHALL NOT count as a change: the points of the value before it stay. Without a `segment` it SHALL show the points of a window of time that ends at the end of what it shows; the view MAY set the window's length, and it SHALL be one hour otherwise.

#### Scenario: A new run starts
- **WHEN** `segment` is `sequence`, run 2 is in progress, and `sequence` changes to 3
- **THEN** the plot drops the points of run 2 and shows the points of run 3 as they arrive

#### Scenario: Repeated equal values
- **WHEN** `segment` is `sequence` and the node reports `sequence` = 2 again without a change
- **THEN** the plot keeps its points

#### Scenario: An idle queue between items
- **WHEN** `segment` is the queue's current item, item A has finished, and the item is empty while the queue is idle
- **THEN** the plot keeps the points of item A
- **AND WHEN** item B starts
- **THEN** the plot drops the points of item A and shows those of item B

#### Scenario: A window of six hours
- **WHEN** a view's x–y plot has no `segment` and a window of six hours, and the shown time is 14:00
- **THEN** the plot shows the points from 08:00 to 14:00

### Requirement: Log axes of an x–y plot
Each axis of an x–y plot widget SHALL be linear unless the view makes it logarithmic. On a logarithmic axis, points whose value on that axis is zero or negative SHALL be left out.

#### Scenario: Log y axis
- **WHEN** `y_scale` is logarithmic and `y` read 1e-9, 1e-6 and 0
- **THEN** the y axis is logarithmic and the plot shows the first two points

### Requirement: X–y plot live and recorded
In a live view the x–y plot SHALL extend with the node's new readings as the other plots do, pairing them as it pairs loaded readings. In a historical view it SHALL show what was recorded up to the chosen time (the segment in force at that time, or the window ending at it) and SHALL follow the chosen time.

#### Scenario: Following the chosen time
- **WHEN** a historical view of a recorded potentiostat session is moved to a time during run 1
- **THEN** the x–y plot shows run 1's points up to that time

#### Scenario: Live pair split across updates
- **WHEN** a live x–y plot pairs exactly and a reading of `x` arrives in one batch of live updates and the `y` reading with its timestamp in the next
- **THEN** the plot draws that point once the `y` reading arrives

### Requirement: Long x–y plots are thinned
An x–y plot SHALL draw at most a fixed number of points per load. It SHALL keep every n-th point, and always the first and the last, when there are more. A live plot SHALL load at most half that number, and SHALL load again, thinned, once its points exceed that number.

#### Scenario: A long run
- **WHEN** the segment holds 200 000 paired readings
- **THEN** the plot draws at most the fixed number, spread evenly over the run, and its last point is the latest reading

### Requirement: Live freshness in display widgets
In a live system view, value and SVG text widgets SHALL apply layout-safe stale styling using theme tokens when a read-only parameter other than `status` exceeds its staleness threshold (`10 × pollinterval` or `60 s`); status widgets and `status` parameters SHALL NOT be styled as stale. All three widgets SHALL expose hover/focus timestamp and `e` details without per-second server re-renders, and value widgets SHALL support opt-in inline age once past the threshold.

#### Scenario: Live value widget greys out without shifting layout
- **WHEN** a live system view shows a read-only `value` in a fixed-width value widget and its reading exceeds the staleness threshold
- **THEN** the widget marks itself stale with muted theme styling without changing its width or adding inline age text, and exposes the age and absolute timestamp on hover or focus

#### Scenario: Live value widget opts into inline age
- **WHEN** a live system view renders a value widget with inline freshness enabled and its reading exceeds the staleness threshold
- **THEN** the widget displays the client-ticking relative age (such as `"updated 1 min ago"`) alongside the value, and hides it while the reading is fresh

#### Scenario: Live SVG text widget reflects staleness
- **WHEN** a live system view shows a read-only `value` parameter in an SVG text widget past its staleness threshold
- **THEN** the widget marks itself stale with muted theme styling and exposes its timestamp details via an SVG `<title>`

#### Scenario: Live status widget exposes last update without greying out
- **WHEN** a live system view shows a module `status` widget whose last status reading is older than the staleness threshold
- **THEN** the widget keeps its active status colour without stale styling and exposes the last update age and absolute timestamp on hover or focus

#### Scenario: Writable parameter in a live value widget never greys out
- **WHEN** a live system view shows a writable `target` parameter that has not changed for two hours
- **THEN** the widget exposes its timestamp details on hover or focus and is not marked stale

### Requirement: Recorded timestamp details in historical widgets
In a historical system view, value, status, and SVG text widgets SHALL NOT attach a live age ticker or apply live-clock staleness styling, and SHALL expose the recorded reading's formatted absolute timestamp (and `e` qualifier when present) on hover or focus.

#### Scenario: Historical value widget has no live staleness
- **WHEN** a historical system view displays a reading recorded three days earlier
- **THEN** the widget is not styled as stale, does not tick on the client, and exposes the recorded reading's absolute timestamp on hover or focus

### Requirement: Values of a disconnected node are marked
In a live view, every widget of a role whose node is disconnected SHALL mark what it shows as the last value of a disconnected node, visibly and in its tooltip. The mark SHALL differ from the stale styling and SHALL NOT rely on colour alone. Status widgets and SVG states SHALL NOT keep their live state colour. The historical view of a distributed system SHALL mark the roles of a node not recorded at the chosen time in the same way, with a tooltip saying so. The historical view of a session SHALL show no such mark.

#### Scenario: Value widget
- **WHEN** the node of role `current` disconnects while the view shows `4.2 A`
- **THEN** the widget still shows `4.2 A`, with the disconnected mark and a tooltip saying that this is the last value of a disconnected node

#### Scenario: Status widget
- **WHEN** a status widget shows busy in its state colour and the node disconnects
- **THEN** it shows the last status text with the disconnected mark, without the busy colour

#### Scenario: Node connects again
- **WHEN** the node reconnects
- **THEN** the marks go away without a reload

#### Scenario: Plot
- **WHEN** a plot widget or trend shows a role whose node is disconnected
- **THEN** the plot keeps its line and carries the disconnected mark

#### Scenario: Node off at a past time
- **WHEN** the potentiostat was off from 18:20 to 18:25, and the historical view of `hotel1` is set to 18:22
- **THEN** its widgets show the values of 18:20 with the mark, their tooltips say that the node was not recorded at this time, and the other nodes' widgets show no mark

#### Scenario: Gap in a session's own history
- **WHEN** the historical view of one node's session is set to a time in a recording gap
- **THEN** the page says that the time was not recorded, as before, and no widget is marked

### Requirement: Absent optional parts are faint
Widgets of an optional role that is absent SHALL be greyed out and barely visible, without a value, a warning or a live colour. They SHALL keep their place in the layout, SHALL NOT react to the pointer other than with a tooltip, and SHALL load no plot data.

#### Scenario: Optional sensor never connected
- **WHEN** a view reads the optional role `power`, and no node has ever provided it
- **THEN** its widgets are drawn faintly in their place, and the tooltip says that this optional part is not there

#### Scenario: The part turns up
- **WHEN** a node providing `power` connects while the live view is open
- **THEN** its widgets show their values at full strength without a reload

### Requirement: Absent expected parts are marked as missing
Widgets of an expected role that is absent SHALL be marked as missing with an icon and the word or a tooltip saying so, in a warning style that does not rely on colour alone. The mark SHALL differ from those for a disconnected node, a stale value, an error the node reports, and an absent optional part.

#### Scenario: Expected sensor never connected
- **WHEN** a view expects `temperature.temperature`, and no node has ever provided it
- **THEN** its widgets carry the missing mark at full strength, and the tooltip names the role and says that no connected node provides it

#### Scenario: Writing to a missing part
- **WHEN** an input names an expected role that is absent
- **THEN** it is disabled and carries the missing mark

### Requirement: Parts whose node has left are marked as missing
A role that a node belonging to the distributed system provided, and that is absent because that node has no running services, SHALL be marked as missing, whether the view expects it or has it as optional, and the tooltip SHALL name that node.

#### Scenario: Optional part of a node that left
- **WHEN** the optional role `pressure.pressure` of the distributed `hotel1.slot1` was provided by `SOTEX_pressure`, whose services then stopped
- **THEN** its widgets carry the missing mark, not the faint style, and the tooltip names `SOTEX_pressure`

#### Scenario: Node only disconnected
- **WHEN** `SOTEX_pressure` loses its connection while its services keep running
- **THEN** its widgets keep the last values with the mark of a disconnected node

#### Scenario: After a restart of the service
- **WHEN** the service restarts while `SOTEX_pressure` is off, and `hotel1.slot1` is opened
- **THEN** the widgets of `pressure.pressure` carry the missing mark, and the tooltip names `SOTEX_pressure`

#### Scenario: Node forgotten
- **WHEN** the user forgets `SOTEX_pressure`
- **THEN** the widgets of the optional `pressure.pressure` are faint again

### Requirement: Whole parts of a drawing follow their role
The widget kit SHALL let a body tie a part of its layout or SVG drawing, with everything drawn in it, to a role or a subsystem role path. The part SHALL be drawn normally when any role the view reads under it resolves, marked as missing when none does and one of them is expected or was provided by a node that left, and faint otherwise. A body SHALL also be able to ask for this state.

#### Scenario: Heater in a synoptic drawing
- **WHEN** a drawing ties its heater symbol, pipe and readings to the subsystem role `temperature_control`, which is optional and absent
- **THEN** the symbol, the pipe and the readings are all faint, and the rest of the drawing is unchanged

#### Scenario: Expected part of a drawing
- **WHEN** a role under `temperature_control` is expected and none is there
- **THEN** the heater is drawn with a dashed warning outline and one missing mark for the whole part, not one per reading

#### Scenario: Body that leaves parts out
- **WHEN** a body leaves out an absent part with `present?/2`
- **THEN** the part is left out as before

#### Scenario: Historical view
- **WHEN** a recorded session of the potentiostat node is opened, whose `slot1` has no temperature sensor
- **THEN** the part is faint or marked as missing by the same rules

### Requirement: A body can ask whether a role can be written to
A view body and its components SHALL be able to ask, per role, whether the role's node is connected and whether the role can be written to now, so that their own controls and values follow the same rules as the widgets.

#### Scenario: A component's own button
- **WHEN** a component draws its own button for role `slot1.queue`, whose node is disconnected, while other nodes of the system are connected
- **THEN** the component can tell, and draw the button disabled

### Requirement: Coloured choices
A definition MAY have a choice widget in the colour of the member it is at, the one the member has on dashboard cards and in plots. Each option SHALL then have the colour of its own member. A choice without a member shown as chosen SHALL have no member's colour.

#### Scenario: Gas of a mass flow controller
- **WHEN** the definition shows the gas of a controller as a coloured choice, and the controller is at `N2`
- **THEN** the choice has the colour that `N2` has on the controller's dashboard card, and offers the other gases in theirs

### Requirement: Confirmed choices
A definition MAY give a choice widget a question. The widget SHALL then ask it, naming the member chosen, before it writes. Without a yes it SHALL write nothing and show the member it was at.

#### Scenario: Gas chosen by accident
- **WHEN** the user picks another gas for a controller and answers the question with no
- **THEN** nothing is sent to the node, and the choice shows the gas from before
