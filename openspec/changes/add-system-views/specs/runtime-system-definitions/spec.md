# Spec Delta

## MODIFIED Requirements

### Requirement: Definitions are checked when loaded
A load SHALL fail when a system or role definition in the directory breaks its contract: a callback is missing, raises, or returns a value of the wrong shape. A system definition's view SHALL be checked the same way for every version it lists, when the definition gives views. A load SHALL also fail when it does not finish within a time limit.

#### Scenario: Role module missing
- **WHEN** a system definition names a role module that the directory does not define
- **THEN** the load fails and names the definition and the role

#### Scenario: Callback raises
- **WHEN** a system definition's `roles` raises for a version it lists
- **THEN** the load fails and the dashboard keeps working with the previous definitions

#### Scenario: Compilation never finishes
- **WHEN** a file loops forever while compiling
- **THEN** the load fails after the time limit, nothing of it keeps running, and later changes are still picked up

#### Scenario: Malformed view
- **WHEN** a system definition's view for version 0 names its required roles as a list of numbers, or gives no body
- **THEN** the load fails, names the definition and the version, and open system views keep the previous definitions

#### Scenario: Definition without views
- **WHEN** a definition written before views existed is loaded
- **THEN** it loads as before

### Requirement: Open pages follow a successful load
After a successful load, an open dashboard, data-browser, system-view or Systems page that shows a node declaring at least one system SHALL show cards, plots, views, matches and links according to the new definitions without a manual reload. It SHALL keep the selected node and module, or the open system and, in a historical view, the chosen time. After a failed load, open pages SHALL keep showing the previous definitions.

#### Scenario: Card changed while the dashboard is open
- **WHEN** a dashboard shows `magcur_x` with a custom card, with `magcur_x` selected, and the card's body is changed in the directory
- **THEN** the page shows the new body, with the same node and `magcur_x` still selected

#### Scenario: Node without systems
- **WHEN** a dashboard shows a node that declares no systems and the directory is reloaded
- **THEN** the page is left as it is

#### Scenario: Failed load
- **WHEN** a load fails while a dashboard shows a custom card
- **THEN** the page keeps showing that card

#### Scenario: Historical view keeps its time
- **WHEN** the historical view of `mag5t_x` is open at 10:03 and the view's body is changed in the directory
- **THEN** the page shows the new body at 10:03

#### Scenario: View-only system
- **WHEN** a dashboard shows a node declaring `gas1` (`GasManifold:0`), for which no definition has role definitions, and a definition giving a `GasManifold:0` view is added
- **THEN** after the load, the node header links `gas1` to its live view
