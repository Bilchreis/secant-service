# Spec Delta

## MODIFIED Requirements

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
