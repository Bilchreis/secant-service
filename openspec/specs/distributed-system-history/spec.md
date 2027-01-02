# distributed-system-history Specification

## Purpose

Shows a system spread over several nodes as it was at any recorded time, assembled from the sessions its nodes had then, so that a past measurement can be looked at as a whole although every node was recorded on its own.

## Requirements

### Requirement: Historical view of a distributed system
A remembered distributed system and each of its subsystems SHALL have a historical view at `/distributed/<path>/history`. It SHALL show the view's body read-only, assembled from the stored descriptions of the sessions of the chosen time. It SHALL open whether or not any of the nodes is running, and SHALL NOT be affected by a conflict among the nodes running now.

#### Scenario: Looking back at a measurement
- **WHEN** the three nodes of `hotel1` were recorded yesterday from 18:00 to 19:00, and the user opens `/distributed/hotel1/history?at=` with yesterday 18:10
- **THEN** the page shows the assembled view of `hotel1` with every node's values of 18:10, and no control can be used

#### Scenario: All nodes off
- **WHEN** no node of `hotel1` is running
- **THEN** its historical view opens all the same

#### Scenario: Subsystem
- **WHEN** the user follows a link of the body to the subsystem `slot1`
- **THEN** `/distributed/hotel1.slot1/history` opens at the same time

#### Scenario: Conflict now
- **WHEN** a second potentiostat puts `hotel1` in conflict, and the user opens yesterday's run
- **THEN** the run shows as before, without the warning

#### Scenario: Unknown system
- **WHEN** the address names a system that is not remembered, or one without a recording
- **THEN** the page says which of the two it is, and shows no timeline

### Requirement: Runs
The recorded time of a distributed system SHALL be divided into runs. A run SHALL reach from the start of a recording of any of its nodes to the end of the last one that began less than an hour after all earlier ones had ended. Only sessions that contributed to the system and are not in the trash SHALL count.

#### Scenario: Nodes restarted during a measurement
- **WHEN** the nodes of `hotel1` were recorded from 18:00 to 19:00, except that the potentiostat was off from 18:20 to 18:25
- **THEN** this is one run from 18:00 to 19:00

#### Scenario: Service restarted
- **WHEN** the service restarts at 17:31 and all nodes get new sessions a few seconds later
- **THEN** the run goes on across the restart

#### Scenario: Two evenings
- **WHEN** `hotel1` was recorded on Tuesday and on Wednesday from 18:00 to 19:00
- **THEN** these are two runs

#### Scenario: Old connection still trying
- **WHEN** a node came back at another address, and the connection to its old one stays disconnected for days
- **THEN** the old connection does not make the run longer

#### Scenario: A node's session in the trash
- **WHEN** the potentiostat's session of a run is moved to the trash
- **THEN** the run shows without the potentiostat, and with it again after the session is restored

### Requirement: The run of a time
The page SHALL show the run that the time in its address belongs to: the last run that began at or before it, or the first run for an earlier time. A time after that run's end SHALL become its end. Without a time, or with one that cannot be read, the page SHALL show the end of the latest run. The end of a run SHALL be the end of its recording, and for one still recording the time the page was opened.

#### Scenario: Address with an interval
- **WHEN** an address has an interval, and no time or one that cannot be read
- **THEN** the page shows the run of the interval's end, and for half an interval or a reversed one the latest run

#### Scenario: Shared address
- **WHEN** the user copies the address with the cursor at 18:10, and a node is recorded again later
- **THEN** the address still opens the same state

#### Scenario: Between two runs
- **WHEN** the address carries a time in the night between Tuesday's and Wednesday's run
- **THEN** the page shows the end of Tuesday's run

#### Scenario: Without a time
- **WHEN** the user opens `/distributed/hotel1/history` while the nodes are being recorded
- **THEN** the page shows the newest recorded state, and the timeline ends at the time the page was opened

#### Scenario: One session in two runs
- **WHEN** a node lost its connection on Tuesday at 19:00 and continued the same session on Wednesday at 18:00, and Tuesday's run is opened
- **THEN** Tuesday's timeline ends at 19:00, and its address opens Tuesday again

### Requirement: The timeline of a run
The page SHALL have the timeline, session interval, scrubbing, playback and speeds of a session's historical view, with the run in place of the session. A gap SHALL be a time in which none of the nodes was recorded. Playback SHALL jump over such gaps only.

#### Scenario: One node off
- **WHEN** playback reaches 18:20, when only the potentiostat went off
- **THEN** it goes on through 18:20 to 18:25

#### Scenario: All nodes off
- **WHEN** no node was recorded from 18:40 to 18:50, and playback reaches 18:40
- **THEN** it goes on at 18:50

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

### Requirement: The sessions of the chosen time
For a chosen time, each node SHALL be shown from its session recorded then or, when there is none, from its last one recorded before in the run. A node first recorded later in the run SHALL be absent. The page SHALL name the nodes not recorded at the chosen time. A node whose recording ended less than 15 seconds before SHALL NOT be named or marked yet, since the end of a recording is only known to about that.

#### Scenario: Before, during and after a change
- **WHEN** the potentiostat came back at 18:25 with a description that adds the module `eis`
- **THEN** the view at 18:10 is assembled without `eis`, at 18:22 likewise and with the potentiostat's values marked, and at 18:30 with `eis`

#### Scenario: Node that came later
- **WHEN** the pressure node was first recorded at 18:30, and the time is 18:10
- **THEN** its roles are shown as absent, as in a live view that never had them

#### Scenario: End of a run
- **WHEN** the nodes of `hotel1` were switched off within ten seconds, and the end of that run is opened
- **THEN** all values are shown without the mark

### Requirement: Nodes that took each other's place
A node not recorded at the chosen time SHALL give way to any node that took its address or one of its roles later. A node that was recorded at that time but had not yet been accepted as part of the system SHALL give way to one that had.

#### Scenario: Node replaced
- **WHEN** `pressure_a` was recorded until 18:20, and `pressure_b` with the same roles from 18:30
- **THEN** the view shows `pressure_a` until 18:30 and `pressure_b` from then on

#### Scenario: Replaced twice
- **WHEN** A provided `x`, was replaced by B with `x` and `y`, and B was replaced by C with only `y`
- **THEN** at the time of C, `x` is absent and not shown from A

#### Scenario: Replacement that came back with less
- **WHEN** A provided `x`, was replaced by B with `x` and `y`, and B came back with only `y`
- **THEN** from then on `x` is absent and not shown from A

#### Scenario: Copy that was accepted later
- **WHEN** C was kept out from 18:00 because A provided its role, A was switched off and forgotten at 18:30, and C became part of the system then
- **THEN** the view at 18:10 shows A

#### Scenario: Another equipment id at the same address
- **WHEN** a node came back at its address with another equipment id
- **THEN** from then on only the new one is shown, also while the recording of the old one is not known to have ended

### Requirement: Times without a view
When the parts recorded at a time do not fit together, or lack what the view requires, the page SHALL say so in place of the body, and name the reasons. The timeline SHALL stay, and the view SHALL come back at a time that has one.

#### Scenario: Required node not there yet
- **WHEN** the view of `hotel1` requires the role `temperature`, whose node was first recorded at 18:05, and the time is 18:02
- **THEN** the page says that `temperature` was missing at this time, and shows the view once the cursor is moved past 18:05

#### Scenario: Two providers at once
- **WHEN** two nodes that both belong to the recordings of `hotel1` provided the role `pressure` at the chosen time
- **THEN** the page names the role and both nodes, and shows no body

### Requirement: Plots show the session at the chosen time
A plot SHALL show the readings of the session its role has at the chosen time, on a time axis that spans the run. When the cursor moves to a time with another session of that node, the plot SHALL change to that one. The page SHALL say that plots end where a session does.

#### Scenario: Crossing a restart
- **WHEN** the cursor moves from 18:10 to 18:40, and the potentiostat has had a new session since 18:25
- **THEN** its plot changes from the readings until 18:20 to those from 18:25, and the plots of the other nodes stay as they are

### Requirement: Scrubbing across sessions
Scrubbing and playback SHALL follow the cursor across session changes as they do within one, and SHALL end at the state of the cursor's time. While the sessions stay the same, reading a state SHALL NOT read descriptions again, and SHALL take as long as in a session's historical view.

#### Scenario: Fast drag over several restarts
- **WHEN** the user drags the cursor across a run with ten restarts and releases it
- **THEN** the view shows the sessions and values of the release time, and nothing of an earlier position replaces them

#### Scenario: Session purged meanwhile
- **WHEN** a session is purged while the page is open, and the cursor moves to a time for which its description has to be read
- **THEN** its node counts as not there at that time, and the page keeps working

#### Scenario: Database fails for a moment
- **WHEN** reading the description of the next session fails
- **THEN** the page keeps the state it shows, and shows the right one after the next move

### Requirement: Moving between runs
The page SHALL list the runs of the system, newest first, each with its start, its length and its nodes, and SHALL let the user go to the previous and the next one. A list that is too long SHALL be shortened, keeping every run reachable.

#### Scenario: Previous evening
- **WHEN** Wednesday's run is on screen and the user goes to the previous run
- **THEN** the page shows the end of Tuesday's run, and the browser's back button returns to Wednesday's

#### Scenario: Switching while playing
- **WHEN** Wednesday's run plays, a state is still being read, and the user goes to Tuesday's
- **THEN** Tuesday's run shows with its own timeline, presets and plots, and nothing of Wednesday's appears in it

#### Scenario: Hundreds of runs
- **WHEN** the system has 300 runs
- **THEN** the list shows the newest ones, and going back run by run still reaches the oldest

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

### Requirement: Earlier sessions are found
When a distributed system is first remembered, the service SHALL add the stored sessions that declare a top-level system of its name to the system's recorded sessions. Sessions that began after the system was accepted SHALL NOT be added, also when the database took its record only later. This SHALL NOT change which nodes belong to the system. It SHALL NOT happen again while the system is remembered.

#### Scenario: Recordings from before
- **WHEN** `hotel1` was recorded for a week before the service remembered distributed systems, and its nodes connect after the update
- **THEN** its history has the runs of that week

#### Scenario: Forgotten and back
- **WHEN** the user forgets `hotel1`, and its nodes connect again the next day
- **THEN** its history has the earlier runs again

#### Scenario: Name used for a subsystem
- **WHEN** an old session declares a system `hotel1` only as part of another system of its own
- **THEN** that session is not added

#### Scenario: Node that was kept out
- **WHEN** a second potentiostat claims a role of `hotel1` after it was remembered, and the service is restarted later
- **THEN** its sessions are not added to the history of `hotel1`

#### Scenario: Node that was kept out while the database was off
- **WHEN** `hotel1` is accepted while the database does not answer, a second potentiostat claims a role of it, and the database answers again
- **THEN** the sessions of the second potentiostat are not added to the history of `hotel1`
