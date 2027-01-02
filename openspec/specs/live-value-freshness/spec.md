# live-value-freshness Specification

## Purpose

Shows how fresh every live SECoP reading is across the dashboard by retaining reading qualifiers (`t` and `e`), ticking reading age on the client without server re-renders, greying out stale read-only readings, and exposing absolute timestamps and uncertainties on hover, focus, and with Advanced on.

## Requirements

### Requirement: Reading qualifiers and receive-time fallback are preserved
The service SHALL retain SECoP qualifiers (`t`, `e`, and any other reported qualifiers) on every live parameter reading, error report, and accepted parameter write reply. When a node omits `t`, the service SHALL record the server receive time separately as a fallback timestamp without injecting a synthetic `t` into the reading's qualifiers.

#### Scenario: Reading carries t and e qualifiers
- **WHEN** a node reports `value` as `[25.0, {"t": 1700000100.5, "e": 0.02}]`
- **THEN** the live display receives both the value `25.0` and its qualifiers `t` and `e`

#### Scenario: Reading omits t qualifier
- **WHEN** a node reports `value` as `[25.0, {}]` without a `t` qualifier
- **THEN** the service records the server receive time separately for age calculation while keeping the reading's qualifiers without a synthetic `t`

#### Scenario: Accepted write reply preserves qualifiers
- **WHEN** a user sets a writable parameter and the node replies with the changed value and qualifiers including `t`
- **THEN** the display retains the reply's qualifiers and updates its freshness timestamp

### Requirement: Timestamp-only refreshes propagate without flooding live views
When a node reports an unchanged value or error with a newer timestamp, the service SHALL store the fresh timestamp immediately and forward timestamp-only refreshes to live subscribers on a throttled cadence (about once per second per parameter). Value or error changes SHALL continue to be broadcast in the normal batch interval.

#### Scenario: Steady polled sensor stays fresh
- **WHEN** a healthy sensor reports the same value `4.2` every second with an advancing `t`
- **THEN** the service stores each fresh `t` and forwards throttled timestamp updates to live views so the reading does not appear stale

#### Scenario: Sub-second steady polling is throttled
- **WHEN** a sensor reports an unchanged value ten times within one second with advancing `t`
- **THEN** the service stores the latest `t` and forwards at most one timestamp-only refresh during the throttle window

#### Scenario: Value change is not delayed by timestamp throttling
- **WHEN** a sensor reports an unchanged value with a newer `t` and 100 ms later reports a different value
- **THEN** the value change is broadcast on the normal batch interval without waiting for the timestamp throttle window

### Requirement: Live reading age updates on the client
Dashboard cards (restricted to main module parameters `value` and `target`) and inspector parameter rows (excluding `status`) SHALL display the reading's relative age (`"updated X s ago"`) only once elapsed time exceeds the staleness threshold (`10 × pollinterval`, or `60 s` when `pollinterval` is absent), using tabular numerals and reserved line height to prevent layout jitter. Age text SHALL tick once per second on the client using a shared timer without LiveView server re-renders.

#### Scenario: Freshly polled reading hides inline age
- **WHEN** a module has `pollinterval` equal to `2` seconds and its `value` updated 10 seconds ago
- **THEN** the inline `"updated X s ago"` text is hidden while hover and focus still expose the reading age and absolute timestamp

#### Scenario: Stale reading reveals inline age without layout shift
- **WHEN** a module has `pollinterval` equal to `2` seconds and its `value` has not updated for 21 seconds
- **THEN** the inline `"updated 21 s ago"` text becomes visible in its reserved line with tabular numerals and advances on the client without LiveView server re-renders

#### Scenario: Secondary config parameters on custom cards omit inline age
- **WHEN** a custom system module card displays a secondary parameter such as `gastype` alongside main module parameters
- **THEN** the secondary parameter does not show an inline `"updated X s ago"` indicator while still exposing timestamp details on hover or focus

#### Scenario: Slight clock skew does not show negative age
- **WHEN** a node's `t` timestamp is slightly ahead of the browser clock
- **THEN** the displayed age clamps at zero seconds rather than showing a negative duration

### Requirement: Stale read-only readings are visually muted
Read-only live parameters other than `status` (including `value` and other read-only measurements) SHALL be marked stale and visually muted using theme tokens when their reading age exceeds `10 × pollinterval` for modules with a positive `pollinterval`, or `60 s` otherwise. Writable parameters (such as `target` and `pollinterval`) and `status` SHALL expose freshness metadata on hover and focus but SHALL NOT be styled as stale.

#### Scenario: Read-only sensor exceeds pollinterval threshold
- **WHEN** a module has `pollinterval` equal to `2` seconds and its read-only `value` has not updated for 21 seconds
- **THEN** the value display is marked stale and styled with muted theme styling

#### Scenario: Read-only sensor without pollinterval uses 60-second fallback
- **WHEN** a module has no positive `pollinterval` and its read-only `value` has not updated for 61 seconds
- **THEN** the value display is marked stale and styled with muted theme styling

#### Scenario: Writable setpoint never greys out as stale
- **WHEN** a writable `target` parameter was last updated 2 hours ago
- **THEN** its age and timestamp details are available, and the value is not styled as stale

#### Scenario: Module status never greys out as stale
- **WHEN** a connected, initialized node's module `status` has not updated past the module's staleness threshold
- **THEN** the module status indicator keeps its active status colour and text without stale styling while still exposing the last update age and timestamp on hover or focus

#### Scenario: Pollinterval update adjusts staleness threshold live
- **WHEN** a module's `pollinterval` changes from `1` second to `10` seconds while the dashboard is open
- **THEN** the staleness threshold for that module's read-only parameters updates from 10 seconds to 100 seconds

### Requirement: Hover, focus, and Advanced timestamp and uncertainty details
Hovering or focusing a live dashboard value (`:hero`, `:row`, `:target`) or module status indicator SHALL expose the reading's absolute timestamp (formatted in the viewer's local time zone with short zone label on the client, matching the app's local-time convention) and the `e` uncertainty qualifier when present. The server SHALL send the reading's time, staleness threshold and `e`; the browser alone SHALL derive the age, the stale mark and the hover details from them. Inline absolute timestamp (in UTC until the client has formatted it) and `e` details SHALL be rendered hidden by default and revealed via CSS when `html[data-advanced="on"]` is active.

#### Scenario: Hovering a value with uncertainty shows absolute time and e
- **WHEN** a reading has `t` and `e = 0.05` and the user hovers or focuses the value
- **THEN** the exposed details include the formatted absolute timestamp and the `e` uncertainty qualifier

#### Scenario: Compact target row stays layout-safe
- **WHEN** a module card renders its `:target` setpoint row
- **THEN** it shows no extra inline relative-age line by default while still exposing age, absolute timestamp, and `e` (if present) on hover or focus

#### Scenario: Advanced reveals inline details
- **WHEN** the document root (`<html>`) has `data-advanced="on"`
- **THEN** inline absolute timestamp and `e` qualifier details become visible without requiring a server round trip
