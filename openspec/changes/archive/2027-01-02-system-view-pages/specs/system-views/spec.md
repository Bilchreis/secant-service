# Spec Delta

## MODIFIED Requirements

### Requirement: A view of a system definition
A system definition MAY give one view per version it handles. A view SHALL name the roles it reads, with the parameters it reads from each, split into required and optional ones, MAY name the commands it runs per role, and SHALL give either a body or pages (`system-view-pages`). A definition without a view SHALL work as before.

#### Scenario: Definition without a view
- **WHEN** a `PowerSupply` system definition handles version 0 with cards and gives no view
- **THEN** its cards and plots are used as before, and a `PowerSupply:0` system is listed on the Systems page without a view

#### Scenario: Neither or both
- **WHEN** a definition in the definitions directory gives a view with neither a body nor pages, or with both
- **THEN** the load is refused with a message that names the definition, and the definitions in use stay
