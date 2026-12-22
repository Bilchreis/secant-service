# Spec Delta

## MODIFIED Requirements

### Requirement: Live values in the view
The live view SHALL update every value it shows as the node reports it, at the rate the dashboard updates, for every parameter the view reads and only for those—including throttled timestamp-only refreshes when a reading's value is unchanged so live freshness stays current. A value the node reports as an error SHALL be shown as that error.

#### Scenario: Value changes
- **WHEN** `magcur_x`'s `value` changes on the node
- **THEN** the live view shows the new value within the dashboard's update interval

#### Scenario: Timestamp-only refresh for a read parameter
- **WHEN** `magcur_x`'s `value` is unchanged but arrives with a newer `t` timestamp after the throttle cadence
- **THEN** the live view updates that parameter's stored timestamp so its widgets remain fresh

#### Scenario: Parameter not read
- **WHEN** a parameter of `magcur_x` that the view does not read changes (other than a role module's `pollinterval` tracked for staleness thresholds)
- **THEN** the view does not re-render for it

## ADDED Requirements

### Requirement: Role module poll intervals are tracked for staleness
A live system view SHALL supply each matched role module's current `pollinterval` (when the module has a positive `pollinterval` parameter) to its widgets for staleness threshold calculation, and update it when `pollinterval` changes, without requiring the system view definition to declare `pollinterval` in `reads`.

#### Scenario: View reads value without declaring pollinterval
- **WHEN** a system view declares only `value` for role `current` and the bound module `magcur_x` has `pollinterval` set to `2` seconds
- **THEN** the live view makes `magcur_x`'s `pollinterval` available to its widgets so `current:value` uses a 20-second staleness threshold

#### Scenario: Role module pollinterval changes live
- **WHEN** `magcur_x`'s `pollinterval` changes from `2` seconds to `5` seconds while the live system view is open
- **THEN** the view updates that role's tracked `pollinterval` so widgets use a 50-second staleness threshold
