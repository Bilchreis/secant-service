# System view widgets

## ADDED Requirements

### Requirement: Coloured choices
A definition MAY have a choice widget in the colour of the member it is at, the one the member has on dashboard cards and in plots. Each option SHALL then have the colour of its own member. A choice without a member shown as chosen SHALL have no member's colour.

#### Scenario: Gas of a mass flow controller
- **WHEN** the definition shows the gas of a controller as a coloured choice, and the controller is at `N2`
- **THEN** the choice has the colour that `N2` has on the controller's dashboard card, and offers the other gases in theirs

### Requirement: Confirmed choices
A definition MAY give a choice widget a question. The widget SHALL then ask it, naming the member chosen, before it writes. Without a yes it SHALL write nothing and show the member it was at.

#### Scenario: Gas chosen by accident
- **WHEN** the user picks another gas for a controller and answers the question with no
- **THEN** nothing is sent to the node, and the choice shows the gas from before
