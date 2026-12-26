# Spec Delta

## MODIFIED Requirements

### Requirement: One lane per node
The timeline SHALL be able to show a lane for each node of the run, named by its equipment id or, without one, its address. A lane SHALL show when the node was recorded and where another session of it began, and SHALL lead to the recording of each session. Lanes SHALL cover the same stretch of time as the cursor's track. They SHALL be collapsed when the page opens, behind a control that says how many nodes the run has, and SHALL stay as the user left them while moving in time and between runs.

#### Scenario: Description changed
- **WHEN** the potentiostat was stopped at 18:20 and came back at 18:25 with a changed description
- **THEN** its lane shows both sessions with the pause between them, and marks where the second one begins

#### Scenario: Node with a new address
- **WHEN** a node with an equipment id comes back at another port
- **THEN** both sessions are in one lane

#### Scenario: Opening a recording
- **WHEN** the user follows the second part of the potentiostat's lane
- **THEN** the recording of that session opens

#### Scenario: A node that kept dropping out
- **WHEN** a node lost its connection thousands of times during a run of three weeks
- **THEN** the page stays usable: lanes and tracks leave out pauses too narrow to be seen at the chosen interval, also when all nodes dropped out together, and show them once the interval is narrow enough

#### Scenario: Short restart in a long run
- **WHEN** a node got a new session after 5 seconds, in a run of three weeks
- **THEN** its lane still marks where the new session begins

#### Scenario: Collapsed at first
- **WHEN** the history of `hotel1` opens on a run with three nodes
- **THEN** no lanes are shown, and a control next to the timeline says "3 nodes"

#### Scenario: Kept open
- **WHEN** the user opens the lanes and then goes to the previous run
- **THEN** the lanes of that run are shown

#### Scenario: Nodes that are off while collapsed
- **WHEN** the lanes are collapsed and the potentiostat was not recorded at the chosen time
- **THEN** the page still names it as not recorded, and times when no node was recorded are still marked on the timeline

#### Scenario: What the plots show while collapsed
- **WHEN** the lanes are collapsed
- **THEN** the page still says that plots end where a session does

### Requirement: Ways to the history
The live view of a remembered distributed system and its entry on the Systems page SHALL link to its historical view. While none of its nodes is running, the list of recorded systems SHALL (`system-recordings`). The recording of a session that contributed to one, and the historical view of its part, SHALL link to the system's history at the time on screen, or at the end of what is shown where there is no chosen time. The historical view SHALL link to the live view while a node of the system is connected, and back to the system in the list of recorded systems.

#### Scenario: System that is off
- **WHEN** none of the nodes of `hotel1` is running
- **THEN** its recordings in the list of recorded systems lead to its history

#### Scenario: From a node's recording
- **WHEN** the user looks at the potentiostat's part of `hotel1` in its session's historical view at 18:10
- **THEN** a link opens the history of the whole `hotel1` at 18:10

#### Scenario: Session of no distributed system
- **WHEN** the user opens the recording of a node that never contributed to one
- **THEN** there is no such link

#### Scenario: Back to the list
- **WHEN** the user goes back from the history of `hotel1` with the page's own button
- **THEN** the list of recorded systems opens with the row of `hotel1` open
