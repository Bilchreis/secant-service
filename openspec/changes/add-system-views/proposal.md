# Proposal

## Why

Today a SECoP system (RFC-104) only shows up as tailored cards for its single modules. Nobody can see or operate the system as a whole, such as a gas dosing manifold with its valves, MFCs and pressure, or a power supply with its current, voltage and limits. Issue #123 asks for *system views*: one tailored GUI per system, built on the guarantees of the system's schema, similar to what MLZ's SPIN offers for a rack of devices, but driven by the node's `systems` property rather than hand-written device lists. The infrastructure for this has landed (bindings, runtime-loaded definitions, schema links, release 0.6.0). This change builds the views on top of it.

Recorded sessions can run for weeks. Besides a live view, a system view is also needed for the past: pick a moment in a recorded session, or play the session back, and see the system's state as it was.

SPIN shows two gaps to close here:
- it can't show and write a single member of a struct parameter (a manifold whose valves are members of one struct);
- its history is a fixed in-memory window that can't be navigated.

## What Changes

- **System views in the system definition.** A system definition can give a *view* per schema version. A view declares the roles it needs and the parameters it reads from each role: required ones, which must be present for the view to match, and optional ones, which are shown when present. It also declares the commands it may run, and gives a body, a HEEx function component. A page writes and runs only what its view declares, and the server checks every write. Roles can reach into subsystems (`X.current` in a `VectorMagnet`). Definitions without a view work as before. Views load and reload from `SECANT_SYSTEMS_DIR` like cards do, and their contract is checked on load.
- **Matching whole systems.** Each `systems` entry of a node, subsystems included, is matched to the first system definition whose name, version and view requirements it meets. Matching uses the stored description only, so it works the same for a live node and a recorded session.
- **A widget kit for view bodies.** Function components that read from one value map, so the same body renders live and historical state:
  - a value with unit, for a parameter or a member path into structs, tuples and arrays (`value.valves.v3`);
  - a status indicator;
  - an input, a toggle (bool or enum) and a choice, each able to write a whole parameter or a single member;
  - a command button;
  - the role module's plot.

  Widgets also come as SVG elements (text, and a state group whose class follows a value and that can be clicked to toggle), so a body can be a synoptic drawing, such as a valve diagram.
- **Writing a single struct member.** A member write sends only that member when the schema marks every other member optional (SECoP `optional`). Otherwise it sends the whole struct: the current value, read fresh from the node, with the member replaced, validated against the datainfo before sending. The widget shows the pending and accepted or failed state, like today's Set field.
- **A Systems page.** A new top-level nav entry, *Systems*, lists every system of every connected node: its name, reference, description and node, and whether a view matches. A matched system opens its **live view** at `/systems/<host:port>/<local_name>`, with values updating as on the dashboard and writes enabled.
- **A historical view with a timeline.** At `/browse/node/<uuid>/systems/<local_name>?at=<time>`, any recorded session, including one still recording, shows the view read-only, as it was at the chosen time. Each shown parameter takes its last reading at or before that time.
  - The timeline spans the session and marks its recording gaps. It can be scrubbed, or played forward at 1×, 10×, 60× or 600×, skipping gaps.
  - The view's plots mark the chosen time and follow it: each shows a window around the cursor, 20 minutes wide until it is zoomed to another width.
  - The URL carries the time, so a moment can be shared.
  - A session that is still recording is shown up to the moment the page was opened.
- **Links.** The node header's systems list (dashboard and data browser) links each matched system to its live or historical view. The live view links to the same system's historical view for its running session.

### Out of scope

- The X–Y plot (voltammogram, impedance), cycle awareness and plot traces from several modules of a system (#123). These come in a follow-up change, as new widgets. In a historical view an X–Y plot should take the chosen time too (`sys.at`, the `"sv-cursor"` event): a point at (A, B) at that time, with the trace after it dimmed.
- Shipping production system definitions (power supply, gas manifold, potentiostat). Only test systems and one example view in the docs are included.
- Declarative, SPIN-like HTML/SVG templates with binding attributes. Views are HEEx. The widget kit is shaped so a template layer could be added on top later.
- Reusing role cards (`SystemRole.card/0`) inside a view. Card bodies keep their routed live components. A view uses the widget kit.
- Stepping to the previous or next change on the timeline, and rewinding the live view in place. The historical view is a separate page.
- A historical view that extends while its session keeps recording (reloading the page extends it).
- Readings the node reported as errors in the historical view: errors are not recorded, so a parameter shows its last good reading. Values the node never sent before the chosen time show as empty.
- Confirmation dialogs, access control and audit logs for writes. Writes behave as on the dashboard. Authorisation comes with the auth phase.
- Views spanning several nodes. RFC-104 systems belong to one node.
- Changing what is recorded, the hypertables or the continuous aggregates.

## Capabilities

### New Capabilities

- `system-views`: the view contract of a system definition, matching a node's systems to views, the Systems page, the live view with its updates and writes, and the links into views.
- `system-view-widgets`: the widget kit for view bodies: what each widget shows and writes, member paths into structured values, single-member writes, SVG widgets, and rendering from a value map so a body works live and historical.
- `system-view-history`: the historical view of a recorded session: state at a chosen time, the timeline with recording gaps, scrubbing, playback, plots that follow the chosen time, and the time in the URL.

### Modified Capabilities

- `system-module-cards`: a system definition may also give a view per version (requirement *System and role definitions*).
- `runtime-system-definitions`: a view's contract is checked when the directory loads, and open system-view pages and the Systems page follow a successful load, as does a dashboard or data-browser page of a node whose systems have no role definitions.

## Impact

- **Behaviours:** `SecantServiceWeb.SystemDefinition` gets an optional callback `view/1`, which returns a `SecantServiceWeb.SystemView` struct or nil. Existing definitions compile and load unchanged.
- **Registry:** `SecantServiceWeb.Systems` gets `views(node)`, which matches a node's `systems` entries to views. `SecantService.Systems` gets a helper that resolves a declared role path into subsystems.
- **Loader:** `SecantServiceWeb.Systems.Build` checks `view/1` for each listed version when it is exported.
- **New web modules:**
  - `SystemsLive.Index` (the Systems page);
  - `SystemsLive.Show` (live view);
  - `NodeBrowserLive.System` (historical view);
  - `SecantServiceWeb.SystemView` (struct and assigns);
  - `SecantServiceWeb.SystemView.Widgets` (widget kit);
  - a timeline component with a colocated hook.
- **Core:**
  - `SecantService.SecNodes.latest_readings/2` reads at or before a time;
  - a pure value-path module reads and replaces members of live (atom-key) and stored (string-key) values;
  - `NodeControl` gets a member write that builds and validates the value to send.
- **Gaps:** `PlotDB.Gaps` exposes the gaps between a session's spans for the timeline.
- **Router and layout:** three routes, and a *Systems* nav entry.
- **No database migration**, no change to recording, node services or the supervision tree.
