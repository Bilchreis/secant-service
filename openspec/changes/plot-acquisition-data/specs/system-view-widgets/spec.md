# Spec Delta

## MODIFIED Requirements

### Requirement: Plot widget
A plot widget SHALL show a role's module plot as the data browser shows it: the role's custom plot when its role definition gives one, otherwise the generic module plot. When the role resolves to a one-dimensional recordable acquisition channel whose controller has a time channel, the plot widget SHALL support acquisition data and the Acquisition / Value source toggle according to the channel's fetch capability and view mode (incremental channels in live and historical views; end-of-cycle channels in historical views), defaulting to acquisition data when available and falling back to parameter readings otherwise. It SHALL extend live in a live view, breaking its lines at recording gaps (or between acquisition cycles in Acquisition mode) as the dashboard does, and show the session's history in a historical view.

#### Scenario: Live plot in a view
- **WHEN** a view has a plot widget for role `current` and `magcur_x` reports new values
- **THEN** the plot extends with them

#### Scenario: Live incremental acquisition plot widget
- **WHEN** a live view has a plot widget for an incrementally fetched acquisition channel and a cycle is running
- **THEN** the plot defaults to acquisition data, updates as new chunks are stored, and allows toggling to the channel's reduced `value` parameter

#### Scenario: Historical end-of-cycle acquisition plot widget
- **WHEN** a historical view has a plot widget for an end-of-cycle acquisition channel in a session with recorded cycles
- **THEN** the plot defaults to acquisition data, follows the timeline cursor, and allows toggling to the recorded `value` parameter
