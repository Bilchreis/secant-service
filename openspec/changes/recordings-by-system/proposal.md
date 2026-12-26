# Proposal

## Why

Recordings can only be listed by node session. Someone looking for last week's measurement on the battery hotel has to know which nodes it consisted of. Distributed systems that are off are listed on the Systems page instead, which is otherwise for live nodes. The historical view also lacks navigation the live view has, and it keeps node details on screen that are rarely needed.

## What Changes

- **The Recordings page can list systems.** A switch at its top changes between *Nodes* (the list there today) and *Systems*.
  - *Systems* has one row per system, the one with the latest recording first. A row opens to the system's recordings, newest first.
  - A recording is a session for a system of one node, and a run for a distributed system.
  - A system without a view is listed too, greyed out and marked "no view".
- **The "off" section leaves the Systems page.** Distributed systems without a running node are found under Recordings → Systems, where they can also be forgotten.
- **The main navigation is ordered Dashboard, Systems, Recordings:** the two pages for live nodes come first.
- **The historical view gets the subsystem menu** of the live view, for systems of one node and distributed ones. Choosing a subsystem keeps the time shown.
- **The node lanes are collapsed** in the historical view of a distributed system, behind a button that says how many nodes there are.
- **Distributed systems get the icon of all other systems,** the four squares, with the number of their nodes as a badge.
- **The way back from a historical view** leads to the system under Recordings → Systems.

### Out of scope

- **Trash, favourites, cleanup and JSON for systems.** They belong to a node's session and stay under *Nodes*.
- **Searching or filtering the list of systems.**
- **Names, notes or tags for a recording.**
- **Closing nodes from the Systems page.** A disconnected node keeps its systems there until it is closed on the dashboard.
- **What a run is,** and how the state at a time is worked out.
- **Remembering between visits** whether the lanes are open, or which list was used last.
- **A database migration.**

## Capabilities

### New Capabilities

- `system-recordings`: finding recordings by system: the switch on the Recordings page, which systems are listed and in what order, what counts as a recording, systems without a view, opening a recording, and forgetting a distributed system that is off.

### Modified Capabilities

- `system-views`: the Systems page no longer lists distributed systems that are off.
- `system-view-navigation`: the order of the main navigation, the subsystem menu in the historical view, and one icon for all systems.
- `distributed-systems`: a system with no node left is found on the Recordings page instead of the Systems page.
- `distributed-system-history`: the lanes are collapsed until opened, and an off system's history is reached from the Recordings page instead of the Systems page.

## Impact

- **Pages:** a new LiveView at `/browse/systems`; `DataBrowserLive.Index` gets the switch; `SystemsLive.Index` loses its off section; `NodeBrowserLive.System` gets the menu, the collapsed lanes and new ways back.
- **Components:** `Layouts`, the `SystemNav` components, the lanes in `SystemView.Runs.Components`, and the four places that use the share icon.
- **Data:** new read-only queries that group stored sessions by the systems they declare. No migration, and nothing new is stored.
- **Addresses:** existing ones stay valid.
- **Specs in flight:** `distributed-systems`, `distributed-system-records` and `distributed-system-history` are merged but not archived. This change's deltas build on theirs, so those are archived first, in that order.
- **Documentation:** `guides/system-views.md` and the README.
