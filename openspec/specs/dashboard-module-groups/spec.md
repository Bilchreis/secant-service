# dashboard-module-groups Specification

## Purpose

Arranges the module cards of a node on the live dashboard by the SECoP group of the modules, and lets the user choose between a heading per group and a compact grid without headings.

## Requirements

### Requirement: Order of the module cards
The dashboard SHALL show a node's module cards by group, the groups in alphabetical order and modules without a group last. Within a group, acquisition cards SHALL come first, and cards of the same kind SHALL be ordered by module name. The order SHALL be the same in the grouped and the compact arrangement.

#### Scenario: Two groups and a module without one
- **WHEN** a node has `valve` and `heater` in group `cryo_stage`, `lamp` in group `optics`, and `pump` without a group
- **THEN** the cards are in the order `heater`, `valve`, `lamp`, `pump`

#### Scenario: Switching keeps the order
- **WHEN** the user switches that node from grouped to compact
- **THEN** the cards are still in the order `heater`, `valve`, `lamp`, `pump`

### Requirement: Grouped arrangement
When a node's cards form more than one group and the grouped arrangement is chosen, each group SHALL have a heading over its cards with its name and the number of its cards that are shown. Modules without a group SHALL be under the heading "Ungrouped". The cards SHALL NOT repeat the name of their group.

#### Scenario: Headings
- **WHEN** a node with `heater` and `valve` in group `cryo_stage` and `pump` without a group is shown grouped
- **THEN** there is a heading "Cryo Stage" with the number 2 and a heading "Ungrouped" with the number 1, and the card of `heater` does not name its group

#### Scenario: Group of advanced modules only
- **WHEN** all modules of group `service` are folded away because the Advanced switch is off
- **THEN** there is no heading "Service"
- **AND** switching Advanced on shows the heading and its cards

### Requirement: Compact arrangement
When the compact arrangement is chosen, there SHALL be no group headings, and a group SHALL NOT start a new row for its module cards. Every card of a module with a group SHALL name that group, including the card of an acquisition controller.

#### Scenario: Small groups share a row
- **WHEN** a node has four groups of one plain module each and the window has room for four cards side by side
- **THEN** compact shows the four cards in one row, each with the name of its group

#### Scenario: Acquisition controller in a group
- **WHEN** an acquisition controller is in group `detectors` and compact is chosen
- **THEN** its card names the group "Detectors"

#### Scenario: Module without a group
- **WHEN** `pump` has no group and compact is chosen
- **THEN** its card shows no group name, and not "Ungrouped" either

### Requirement: Choosing the arrangement
The dashboard SHALL let the user switch between grouped and compact, and SHALL show which is in effect, also to assistive technology. Switching SHALL take effect at once. It SHALL NOT change the module that is open, nor lose anything typed into the page.

#### Scenario: Switching to compact
- **WHEN** a node with several groups is shown grouped and the user chooses compact
- **THEN** the headings go away, the cards name their groups, and compact is marked as chosen

#### Scenario: Module open
- **WHEN** the panel of `heater` is open with a target typed but not sent, and the user switches the arrangement
- **THEN** the panel of `heater` is still open and the typed target is still there

### Requirement: Grouped by default
The arrangement SHALL be grouped unless the user has chosen otherwise, at every width of the window.

#### Scenario: First visit
- **WHEN** the dashboard is opened in a browser in which nothing was chosen yet, on a phone or on a large screen
- **THEN** the cards are grouped

### Requirement: The choice is kept per browser
The choice SHALL hold for all nodes and SHALL be kept in the browser over reloads and new visits. It SHALL NOT affect other browsers. A page opened with compact chosen SHALL NOT show the headings first. Where the browser cannot store it, the choice SHALL hold until the page is reloaded.

#### Scenario: Reload
- **WHEN** the user has chosen compact and reloads the page
- **THEN** the cards are compact from the start, without the headings showing for a moment

#### Scenario: Another node
- **WHEN** the user has chosen compact and opens another node with several groups
- **THEN** its cards are compact too

#### Scenario: Another user
- **WHEN** one user chooses compact while another has the same node open in a different browser
- **THEN** nothing changes for the other user

#### Scenario: Storage full
- **WHEN** the browser refuses to store the choice, as when its storage is full, and the user chooses compact
- **THEN** the cards are compact until the page is reloaded, and grouped after that

### Requirement: No choice without several groups
When a node's cards form only one group, or no module has a group, there SHALL be no headings and no switch, and the cards of a single named group SHALL name it. The user's choice SHALL be kept for other nodes.

#### Scenario: Single group
- **WHEN** all modules of a node are in group `cryo_stage`
- **THEN** there is no heading and no switch, and each card names "Cryo Stage"

#### Scenario: Node without groups
- **WHEN** no module of a node has a group
- **THEN** there is no heading and no switch, and the cards show no group name

#### Scenario: Back to a node with groups
- **WHEN** the user has chosen compact, opens a node with a single group, and then one with several
- **THEN** the cards of the last node are compact

### Requirement: Other lists of modules stay grouped
The choice SHALL only affect the module cards. The list of modules at the side of the dashboard and in the data browser SHALL show its groups in both arrangements.

#### Scenario: Compact cards
- **WHEN** compact is chosen for a node with several groups
- **THEN** the list of modules at the side still shows the names of the groups over their modules
