# Spec Delta

## ADDED Requirements

### Requirement: Values of a disconnected node are marked
In a live view, every widget of a role whose node is disconnected SHALL mark what it shows as the last value of a disconnected node, visibly and in its tooltip. The mark SHALL differ from the stale styling and SHALL NOT rely on colour alone. Status widgets and SVG states SHALL NOT keep their live state colour. A historical view SHALL show no such mark.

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
A role that a node provided since the service started, and that is absent because the services of that node stopped, SHALL be marked as missing, whether the view expects it or has it as optional, and the tooltip SHALL name that node.

#### Scenario: Optional part of a node that left
- **WHEN** the optional role `pressure.pressure` of the distributed `hotel1.slot1` was provided by `SOTEX_pressure`, whose services then stopped
- **THEN** its widgets carry the missing mark, not the faint style, and the tooltip names `SOTEX_pressure`

#### Scenario: Node only disconnected
- **WHEN** `SOTEX_pressure` loses its connection while its services keep running
- **THEN** its widgets keep the last values with the mark of a disconnected node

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

## MODIFIED Requirements

### Requirement: Values that cannot be read
A widget whose role, parameter or path does not resolve, or whose path does not fit the value's shape, SHALL show itself as missing and SHALL NOT fail the view, except that a widget of an absent optional role SHALL be shown as a part that is not there. A parameter the view does not declare SHALL be treated as missing.

#### Scenario: Optional role absent
- **WHEN** a widget names optional role `power` and the system maps no `power`
- **THEN** the widget is shown faintly, as a part that is not there, and the rest of the view renders

#### Scenario: Path into a number
- **WHEN** a widget names path `valves.v3` and the latest `value` is the number 5
- **THEN** the widget is shown as missing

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

### Requirement: When writing is disabled
Writing and command widgets SHALL be disabled in a historical view, while the node of the widget's role is disconnected, and for read-only parameters. A disabled widget SHALL still show its value.

#### Scenario: Read-only parameter
- **WHEN** a toggle names a read-only parameter
- **THEN** it shows the value and cannot be clicked

#### Scenario: One of two nodes disconnected
- **WHEN** node B of a distributed system disconnects and node A stays connected
- **THEN** the writing widgets of node B's roles are disabled, and those of node A's roles still work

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
