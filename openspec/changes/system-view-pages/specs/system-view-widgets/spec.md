# System view widgets

## ADDED Requirements

### Requirement: Coloured choices
A definition MAY have a choice widget in the colour of the member it is at, the one the member has on dashboard cards and in plots. Each option SHALL then have the colour of its own member. A choice without a member shown as chosen SHALL have no member's colour.

#### Scenario: Gas of a mass flow controller
- **WHEN** the definition shows the gas of a controller as a coloured choice, and the controller is at `N2`
- **THEN** the choice has the colour that `N2` has on the controller's dashboard card, and offers the other gases in theirs
