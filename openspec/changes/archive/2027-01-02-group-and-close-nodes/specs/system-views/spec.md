# Spec Delta

## MODIFIED Requirements

### Requirement: The Systems page
The service SHALL have a Systems page, reached from the main navigation. It SHALL have a section per equipment id, listing every `systems` entry of one of its nodes with running services: its local name, system reference, description and node, whether it is a subsystem of another entry, and whether it has a view. An entry with a view SHALL link to its live view. Subsystems SHALL be collapsed under the entries containing them until those are expanded.

#### Scenario: Two nodes with systems
- **WHEN** node A declares `mag5t` and `mag5t_x`, and node B declares `gas1`
- **THEN** the page lists all three with their nodes, and `mag5t_x` is shown as part of `mag5t`

#### Scenario: No systems
- **WHEN** no connected node declares systems
- **THEN** the page says so and links to the dashboard

#### Scenario: Subsystems collapsed
- **WHEN** the page opens and `mag5t` contains `mag5t_x`
- **THEN** `mag5t` is shown with its number of subsystems and `mag5t_x` is hidden, until the user expands `mag5t`; the systems expanded stay expanded while the page updates

#### Scenario: Several nodes of one equipment id
- **WHEN** 27 nodes with equipment id `sim_reactor_cell` declare `reactor`
- **THEN** the page has one section for `sim_reactor_cell` that lists `reactor` once

### Requirement: The Systems page follows the nodes
The Systems page SHALL update without a reload when a node's services start or stop, when a node's description changes, when a node connects, disconnects or is closed, and after a successful load of the system definitions.

#### Scenario: Node connects
- **WHEN** the Systems page is open and a node declaring `gas1` gets its services started
- **THEN** `gas1` appears on the page

#### Scenario: View added in the directory
- **WHEN** the Systems page is open and a definition giving a view for `GasManifold:0` is added to the definitions directory
- **THEN** after the load, `gas1` links to its live view

#### Scenario: Node closed
- **WHEN** the Systems page is open and the only node with equipment id `lab_a` is closed
- **THEN** its section goes away

## ADDED Requirements

### Requirement: Sections of nodes without an equipment id
On the Systems page, a node without an equipment id SHALL have a section of its own.

#### Scenario: Two nodes without an equipment id
- **WHEN** two nodes without an equipment id declare systems
- **THEN** the page has a section for each, named by its address

### Requirement: Node of a section
A section of the Systems page SHALL show the systems of the first online node in address order, or with none online of the node that disconnected last, until the user chooses another. It SHALL show that node's address and connection state. A section with several nodes SHALL have a dropdown to choose one, in the order and with the labels of the dashboard's dropdown. A chosen node SHALL stay chosen while the page is open and the node is listed.

#### Scenario: Online node first
- **WHEN** `sim_reactor_cell` has one online node and 26 disconnected ones and the page opens
- **THEN** the section shows the systems and the address of the online node

#### Scenario: Another node chosen
- **WHEN** the user chooses a disconnected node whose description declares `reactor` and `heater`, while the online one declares only `reactor`
- **THEN** the section lists `reactor` and `heater`, their links lead to the chosen node, and it stays chosen when another node connects

#### Scenario: Chosen node closed
- **WHEN** the chosen node is closed
- **THEN** the section shows the node it would show without a choice

#### Scenario: Expanded systems
- **WHEN** the user has expanded `mag5t` and chooses another node of the section that also declares `mag5t`
- **THEN** `mag5t` is still expanded
