# reading-qualifiers Specification

## Purpose
Keeps the qualifiers a SEC node sends with a value, so a recorded reading carries the same information as the live one: the uncertainty `e`, and the custom qualifiers a node defines with a `_` prefix.

## Requirements

### Requirement: Recorded qualifiers
Every qualifier a node sends with a value, except `t`, SHALL be recorded with the reading and read back with the same name and JSON value. This SHALL cover the standard qualifier `e`, custom qualifiers (names starting with `_`), and unknown names without the prefix, which are recorded but given no meaning. `t` SHALL be recorded as the reading's timestamp only.

#### Scenario: Uncertainty
- **WHEN** a node sends `[21.5, {"t": 1700000000.0, "e": 0.01}]`
- **THEN** the reading's timestamp is 1700000000.0 and its qualifiers read back as `{"e": 0.01}`

#### Scenario: Custom qualifiers of any JSON type
- **WHEN** a node sends the qualifiers `{"t": 1700000000.0, "_source": "pt100", "_raw": [1, 2.5], "_state": {"ok": true}}`
- **THEN** the reading's qualifiers read back as `{"_source": "pt100", "_raw": [1, 2.5], "_state": {"ok": true}}`

#### Scenario: Structured uncertainty
- **WHEN** a struct value arrives with `"e": {"x": 0.1, "y": 0.2}`
- **THEN** `e` reads back as `{"x": 0.1, "y": 0.2}`

#### Scenario: Unknown qualifier without prefix
- **WHEN** a node sends the qualifier `"note": "calibrated"`
- **THEN** it reads back as sent, and the value is recorded and shown as without it

#### Scenario: NUL character
- **WHEN** a qualifier's name or value holds a NUL character
- **THEN** all qualifiers of the reading read back as sent

#### Scenario: No name is reserved
- **WHEN** a node sends a custom qualifier `"_json": "abc"` together with `"e": 0.01`
- **THEN** both read back as sent

#### Scenario: Names the service uses itself
- **WHEN** a node sends qualifiers named `"$json"`, `"__struct__"` or `"nil"`, at the top or inside a custom qualifier
- **THEN** they read back as sent, and the node's other values keep being recorded

### Requirement: Readings without qualifiers
A reading for which the node sent no qualifier other than `t` SHALL read back with an empty set of qualifiers, including readings recorded before this requirement.

#### Scenario: Only a timestamp
- **WHEN** a node sends `[21.5, {"t": 1700000000.0}]`
- **THEN** the reading's qualifiers read back as empty

### Requirement: Qualifiers tell readings apart
A live value SHALL count as a repeat, and not be recorded again, only when its timestamp, its value and its qualifiers are all the same as those of the parameter's last received reading. After a restart, the recorded reading with the latest timestamp SHALL take that place. A value already known when recording starts SHALL still be recorded only if its timestamp is newer than that of every recorded reading of the parameter.

#### Scenario: Changed uncertainty
- **WHEN** a node sends `[21.5, {"t": 5.0, "e": 0.1}]` and then `[21.5, {"t": 5.0, "e": 0.2}]`
- **THEN** both readings are recorded

#### Scenario: Resent after a reconnect
- **WHEN** a node resends its last value with the same timestamp and qualifiers, also after the service was restarted
- **THEN** it is not recorded again

#### Scenario: Resent after an update of the service
- **WHEN** the last reading was recorded without qualifiers by an earlier version, and the node resends it after the update
- **THEN** it is not recorded again

### Requirement: Large qualifiers don't cost other readings
While the database takes writes, a reading SHALL NOT be dropped because of the size of its qualifiers or value, nor because of the size of another reading's, unless the write buffer fills up while a write is still running.

#### Scenario: One huge qualifier
- **WHEN** a node sends a value, and then another with a custom qualifier larger than the whole write buffer
- **THEN** both readings are recorded

### Requirement: Qualifiers in historical system views
A system view that shows a past time SHALL carry the qualifiers recorded with each reading, as a live view carries those received.

#### Scenario: Uncertainty at a past time
- **WHEN** a historical system view shows a reading recorded with `e` 0.01
- **THEN** the value has the uncertainty 0.01 and the reading's own timestamp
