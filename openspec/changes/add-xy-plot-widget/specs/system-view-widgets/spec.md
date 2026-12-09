## ADDED Requirements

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
