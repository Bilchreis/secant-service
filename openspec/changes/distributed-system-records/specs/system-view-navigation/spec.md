# Spec Delta

## MODIFIED Requirements

### Requirement: Top-level systems
A top-level system SHALL be a `systems` entry of a node with running services that is no other entry's subsystem, as on the Systems page. A distributed system SHALL be a top-level system of its own, and the parts it is assembled from SHALL NOT be top-level systems. It SHALL get a tab only while at least one of its nodes has running services. A top-level system SHALL be openable when it has a view or one of its subsystems, at any depth, has one. Only openable top-level systems SHALL get a tab. A subsystem shared by several systems SHALL count under the first that reaches it, as on the Systems page. A subsystem in both a system of the node's own and a part of an assembled one SHALL count under the node's own.

#### Scenario: Top-level system with a view
- **WHEN** node `192.168.178.21:10801` declares `gas_dosing` (`RockitGasDosing:0`), which has a view, with subsystems `mfc_1` … `mfc_10`
- **THEN** `gas_dosing` gets a tab, and none of its subsystems does

#### Scenario: Top-level system whose subsystem has the view
- **WHEN** `mag5t` (`VectorMagnet:0`) has no view and its subsystem `mag5t_x` (`PowerSupply:0`) has one
- **THEN** `mag5t` gets a tab

#### Scenario: No view anywhere in the tree
- **WHEN** `cryo1` has no view and none of its subsystems has one
- **THEN** `cryo1` gets no tab and stays listed on the Systems page

#### Scenario: Distributed system
- **WHEN** nodes A and B both contribute to `hotel1`, which has a view
- **THEN** `hotel1` gets one tab, and neither node's part gets a tab

#### Scenario: Parts that do not fit together
- **WHEN** the parts of `hotel1` on nodes A and B do not fit together, and each has a view of its own
- **THEN** each part gets a tab with its node

#### Scenario: Distributed system that is off
- **WHEN** `hotel2` is remembered, and none of its nodes has running services
- **THEN** it gets no tab, except on its own page if it was open when the last node went
