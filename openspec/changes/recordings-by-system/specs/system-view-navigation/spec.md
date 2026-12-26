# Spec Delta

## ADDED Requirements

### Requirement: Order of the main navigation
The main navigation SHALL list the dashboard, the Systems page and the Recordings page in this order. The historical view of a system SHALL count as part of the Recordings page.

#### Scenario: Any page
- **WHEN** the user opens a page of the service
- **THEN** the main navigation reads Dashboard, Systems, Recordings

#### Scenario: Historical view
- **WHEN** the historical view of a system is open
- **THEN** Recordings is marked

### Requirement: Subsystem menu in the historical view
The header of a historical view SHALL have the subsystem menu of the live view, built from the description recorded at the time shown. Choosing an entry SHALL open its historical view in the same session or distributed system, at the time on screen when it is chosen, and with the session interval when that contains this time.

#### Scenario: System of one node
- **WHEN** the historical view of `gas_dosing` is open at 10:03:12, and the user chooses `mfc_3` in the menu
- **THEN** the historical view of `mfc_3` in the same session opens at 10:03:12, and its menu marks `mfc_3`

#### Scenario: Distributed system
- **WHEN** the history of `hotel1` is open at 18:10 with the interval 18:00–18:30, and the user chooses `slot1`
- **THEN** `/distributed/hotel1.slot1/history` opens at 18:10 with that interval

#### Scenario: Chosen during playback
- **WHEN** playback started at 18:00, 18:20 is on screen, and the user chooses `slot1`
- **THEN** the history of `slot1` opens at 18:20, also when playback has already moved the interval past 18:20

#### Scenario: Subsystem that came later
- **WHEN** the node of `slot2` was first recorded at 18:30, and the cursor moves from 18:10 to 18:40
- **THEN** the menu lists `slot2` from then on

#### Scenario: Time without a view
- **WHEN** the nodes recorded at the chosen time do not fit together
- **THEN** the menu keeps the entries it had, so that the user can still leave the page with it

#### Scenario: System on screen not there yet
- **WHEN** the history of `slot2` is open at a time before its node was first recorded, and only `hotel1` has a view then
- **THEN** the menu lists `hotel1`

#### Scenario: No subsystem with a view
- **WHEN** no other system in the tree of the one on screen has a view
- **THEN** the header has no subsystem menu

### Requirement: The way back from a historical view
The historical view SHALL lead back to the list of recorded systems, with the row open that lists what is on screen: that of the top-level system. For a session's part of a distributed system that is the row of the distributed one. When it cannot be told, no row SHALL be open. The view of a session SHALL also lead to the recording of its node.

#### Scenario: Subsystem of one node
- **WHEN** the historical view of `mfc_3`, a subsystem of `gas_dosing`, is open and the user goes back
- **THEN** the list of recorded systems opens with the row of `gas_dosing` of that equipment id open

#### Scenario: Part of a distributed system
- **WHEN** the historical view of the potentiostat's part of `hotel1` is open in its session, and the user goes back
- **THEN** the row of the distributed system `hotel1` is open

#### Scenario: Recording that is gone
- **WHEN** the address names a session that was deleted, and the user goes back
- **THEN** the list opens with no row open

#### Scenario: To the node
- **WHEN** the historical view of `gas_dosing` is open at an interval
- **THEN** a link leads to the recording of its node, with that interval

### Requirement: One icon for systems
Wherever systems are marked with an icon, distributed systems SHALL have the same one as systems of one node. A distributed system SHALL be told apart by the number of nodes that belong to it, shown with the icon and available to screen readers. The icon SHALL NOT stand for anything else.

#### Scenario: Link to the whole system
- **WHEN** a page of a node's part links to all of `hotel1`, which has three nodes
- **THEN** the link has the icon of systems and the number 3

#### Scenario: Link to the dashboard
- **WHEN** the live view of a system links to its node's dashboard
- **THEN** the link has another icon than systems have
