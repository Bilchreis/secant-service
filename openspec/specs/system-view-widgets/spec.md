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
A widget whose role, parameter or path does not resolve, or whose path does not fit the value's shape, SHALL show itself as missing and SHALL NOT fail the view. A parameter the view does not declare SHALL be treated as missing.

#### Scenario: Optional role absent
- **WHEN** a widget names optional role `power` and the system maps no `power`
- **THEN** the widget is shown as missing and the rest of the view renders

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
The service SHALL refuse, without sending anything, a write or command from the page unless the view declares the parameter or command for that role, the member path fits the parameter's datainfo, the parameter is not read-only, and the page shows the node's current session while it is connected. This SHALL hold for any event the browser sends, not only for those its widgets produce.

#### Scenario: Forged write to a read-only parameter
- **WHEN** the browser sends a write event for read-only `status`, or for a parameter or command the view does not declare
- **THEN** nothing is sent to the node

#### Scenario: Stale page after a reconnect
- **WHEN** the node reconnected with a new session and a write arrives before the page has re-matched
- **THEN** nothing is sent to the node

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
A writing widget SHALL show while its write is pending, and then whether the node accepted it or the error it replied with. While one write of a parameter is pending, further writes of that parameter from the same page SHALL be refused, for at most 30 s when no reply comes. Text typed into an input SHALL survive live updates of the view.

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
Writing and command widgets SHALL be disabled in a historical view, while the node is disconnected, and for read-only parameters. A disabled widget SHALL still show its value.

#### Scenario: Read-only parameter
- **WHEN** a toggle names a read-only parameter
- **THEN** it shows the value and cannot be clicked

### Requirement: SVG widgets
A body SHALL be able to place values and states in an SVG drawing: a text element that shows a value as the value widget does, and a group whose state follows a value (bool, enum member or status) and can be styled per state. When that group names a writable bool or two-member enum in a live view, clicking it SHALL toggle it as a toggle widget does.

#### Scenario: Valve in a diagram
- **WHEN** a body draws valve `v3` as an SVG group bound to `value.valves.v3`, and `v3` is `true`
- **THEN** the group carries the open state, and clicking it in the live view closes the valve

### Requirement: Plot widget
A plot widget SHALL show a role's module plot as the data browser shows it: the role's custom plot when its role definition gives one, otherwise the generic module plot. It SHALL extend live in a live view, breaking its lines at recording gaps as the dashboard does, and show the session's history in a historical view.

#### Scenario: Live plot in a view
- **WHEN** a view has a plot widget for role `current` and `magcur_x` reports new values
- **THEN** the plot extends with them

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
