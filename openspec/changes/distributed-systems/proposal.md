# Proposal

## Why

A real setup is often several SEC nodes: the SOTEX battery hotel has its potentiostats, temperatures and pressures on three. A system view reads one node, so showing the hotel takes a fourth node that proxies about 120 modules, and that proxy is a single point of failure and carries all the traffic. The draft SECoP RFC-110 lets each node declare its part of a system under a shared root name instead. A prototype against the SOTEX nodes showed that the service can assemble these parts with the existing views unchanged.

The prototype also showed that a view must say which of its values come from a node that is no longer connected. That is missing for single-node views today as well.

## What Changes

- Top-level systems with the same local name on several running nodes are assembled into one *distributed system*, merged from the root down by role name, as RFC-110 describes.
- A distributed system, and each of its subsystems, has a live view of its own. Values, plots, writes and commands go to the node of each role.
- The Systems page and the tabs show a distributed system once, with its contributing nodes, instead of once per node.
- The dashboard's “System view” button becomes one part for the node's own systems and one for each distributed system the node contributes to.
- A node's part of an assembled system has no view of its own any more: its address leads to the assembled system. A view of just one node is a system that node declares for itself, next to the shared root.
- Parts that contradict each other are not assembled. They stay with their nodes, and the Systems page gives the reasons.
- A contributing node that goes away is reported as missing for as long as the service remembers it.
- In every live system view, widgets of a disconnected node mark their value as its last one, visibly different from a stale value.
- Parts of a system that are not there stay visible: an optional part no node has ever provided is greyed out and barely visible.
- View definitions get a third level between `required` and `optional`: `expected`, for a part that a complete system has but the view works without. When absent it is clearly marked as missing, and the header names it. `required` keeps its meaning: without such a part the view does not open. The page then says what the view needs.
- Bodies can tie whole parts of a synoptic drawing to a role, so that a part fades or is marked as one.
- Writing is enabled per role, by whether that role's node is connected. Bodies and their components can ask for it.
- Bodies can link to the views of their subsystems. Definitions no longer need to look these up in the database.
- **BREAKING** for deployments: two unrelated nodes that use the same name for a top-level system are now taken for one system. Such names have to be unique, like equipment ids.

### Out of scope

- A historical view of an assembled system. It is wanted and planned as the next change. Until then a recorded session keeps showing its own node's part.
- Checking that every role the schema requires is there. The service does not read schema definitions; what a view requires or expects is what its definition declares. secop-checker checks several descriptions together.
- Remembering contributing nodes across a restart of the service, and any way to list expected nodes.
- Assembling the bindings behind the dashboard's and data browser's module cards and plots. These stay per node.
- An opt-in marker or a list of systems to assemble. RFC-110 has none (its open question 1).
- A view the service makes up for a node that declares no system of its own. The dashboard is that view.
- Changes to the sotex-potentiostats, secant-systems and secop-checker repositories.

## Capabilities

### New Capabilities

- `distributed-systems`: assembling systems from the parts several nodes declare, when parts do not fit, which nodes contribute or are missing, and the live view over several nodes.

### Modified Capabilities

- `system-views`: the Systems page lists parts of a distributed system once; a disconnected node's last values are marked; views can declare expected roles; the header names missing parts, and a view that cannot open names what it needs; the link to history is only there for a system of one node; the dashboard leads to a node's own and its distributed systems separately; bodies can link to subsystem views.
- `system-view-navigation`: a distributed system gets one tab, and its nodes' parts get none.
- `system-view-widgets`: a disconnected node's widgets are marked; absent optional parts are faint and absent expected ones marked as missing, singly and as whole parts of a drawing; writes and commands depend on the node of the role; bodies can ask whether a role can be written to.

## Impact

- **Code**: a new assembly module and a new supervised process; `SystemsLive.Show` and `SystemsLive.Index`; the system view context and widgets; `SystemNav`; the dashboard's node header (`SystemLinks`); `PlotCache` and `Topics` (plot updates that name their node); `assets/css/app.css`.
- **Database**: no migration, and no change to what is recorded.
- **Nodes**: a node that should have a view of its own declares a second root. The SOTEX temperature and pressure nodes had one (`BatteryHotelTemperatureControl`, `BatteryHotelPressureControl`) until the prototype branch removed it.
- **Definitions**: existing view definitions keep working. To show missing parts they have to declare them as expected, and stop leaving absent parts out of their drawings. This concerns the SOTEX and ROCK-IT views. secant-systems can later drop its own subsystem lookup and use the per-role check in its queue editor.
- **Dependencies**: the secop-checker pin moves to a version that reports a missing required role as a warning, because a node declaring only its part would otherwise fail its check. That version is so far only on a branch.
- **Docs**: `guides/system-views.md`.
