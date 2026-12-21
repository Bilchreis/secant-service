# Spec Delta

## ADDED Requirements

### Requirement: Live freshness in display widgets
In a live system view, value, status, and SVG text widgets SHALL apply layout-safe stale styling using theme tokens when a read-only parameter exceeds its staleness threshold (`10 × pollinterval` or `60 s`), and SHALL expose age, formatted absolute time, and `e` (if present) on hover or focus without server re-renders per second. Value widgets SHALL omit inline age text by default and SHALL support opting into inline age display.

#### Scenario: Live value widget greys out without shifting layout
- **WHEN** a live system view shows a read-only `value` in a fixed-width value widget and its reading exceeds the staleness threshold
- **THEN** the widget marks itself stale with muted theme styling without changing its width or adding inline age text, and exposes the age and absolute timestamp on hover or focus

#### Scenario: Live value widget opts into inline age
- **WHEN** a live system view renders a value widget with inline freshness enabled
- **THEN** the widget displays the client-ticking relative age (such as `"updated 3 s ago"`) alongside the value

#### Scenario: Live status and SVG text widgets reflect staleness
- **WHEN** a live system view shows a read-only parameter in a status widget or an SVG text widget past its staleness threshold
- **THEN** the widget marks itself stale with muted theme styling and exposes its timestamp details (via hover/focus title or SVG `<title>`)

#### Scenario: Writable parameter in a live value widget never greys out
- **WHEN** a live system view shows a writable `target` parameter that has not changed for two hours
- **THEN** the widget exposes its timestamp details on hover or focus and is not marked stale

### Requirement: Recorded timestamp details in historical widgets
In a historical system view, value, status, and SVG text widgets SHALL NOT attach a live age ticker or apply live-clock staleness styling, and SHALL expose the recorded reading's formatted absolute timestamp (and `e` qualifier when present) on hover or focus.

#### Scenario: Historical value widget has no live staleness
- **WHEN** a historical system view displays a reading recorded three days earlier
- **THEN** the widget is not styled as stale, does not tick on the client, and exposes the recorded reading's absolute timestamp on hover or focus
