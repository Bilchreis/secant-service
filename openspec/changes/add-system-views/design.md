# Design

## Context

See proposal.md (Why) for the motivation. The requirements are in `specs/system-views`, `specs/system-view-widgets` and `specs/system-view-history`. This section covers the state of the code that shapes the approach.

**Systems and definitions.**
- `SecantService.Systems` reads a node's `systems` property into per-module bindings (`bindings/1`) and into a tree of entries with roles, modules and subsystems (`tree/1`). Both are total over node-controlled input. `tree/1` collapses a repeated subsystem into a `repeat?` leaf.
- `SecantServiceWeb.Systems` finds the definitions (directory first, then built-in, without the disabled ones; `configured/0`) and matches *modules* to role definitions (`matches/2`). Card bodies are fetched at render through `Systems.card/1`, which calls `role.card()`, so no page keeps a body function across loads.
- `SecantServiceWeb.SystemDefinition` has three required callbacks: `system/0`, `versions/0` and `roles/1`. When the directory loads, `SecantServiceWeb.Systems.Build` checks every definition's callbacks (`check_definition/2`, `check_role/4`); a missing callback is a breach.
- A successful load bumps `Systems.generation/0` and broadcasts `{:system_definitions, generation}`. The dashboard and the node browser then re-mount in place with `push_navigate(replace: true)`, but only when the node has module bindings (`systems.bindings != %{}`, `dashboard_live/index.ex:408`).

**Live values.**
- `NodeValues` publishes `{:value_updates, node_id, %{{module, param} => processed}}` every 250 ms on `Topics.processed_values/1`. `processed` has the shape of `NodeValues.process_data_report/3`:
  - `%{data_report: [value, qualifiers], datainfo:}`;
  - `%{error_report: [cls, msg, q], datainfo:}`;
  - for `status`, additionally `stat_code` and `stat_color`.

  Live qualifiers have atom keys (`%{t: …}`). `process_data_report("status", …)` pattern-matches `[[code, text], _]` and raises on anything else (`node_values.ex:270`).
- `NodeValues.get_snapshot/1` returns the stored record and the current values (`values[module][param]`) atomically. The dashboard subscribes *before* it takes the snapshot (`index.ex:70-90`).
- The plot topic (`Topics.plot_data/1`) carries `{:plot_data, [{module, param, report}]}` and `{:recording, kind, ms, reason}`. The dashboard forwards both to its `HistoryDB` (`index.ex:463-485`), sending one `send_update` per reading with a single `parameter`.
- Live struct values have atom keys for every member name that is an existing atom (`parser.ex:113-119`). Stored values have string keys.

**Writes.**
- `ParameterValueDisplay` keeps its draft server-side in `set_form`, and checks `readonly` server-side (`parameter_value_display.ex:215`).
- It validates with `NodeControl.validate/3` → `validate_against_datainfo/2`. `validate_struct/2` honours `optional` and checks **string** keys (`node_control.ex:430-440`).
- It sends a JSON-encoded string through `NodeControl.change/1` → `NodeStatem.change/4` in a `Task`, guarded by `InFlight.claim({:set, host, port, module, param})`, and releases on `{:in_flight_done, key}` (`index.ex:426`).
- `InFlight` is process-local, and an entry expires after 30 s.
- `NodeStatem.execute_command/4` interpolates its value into the protocol line unchecked (`node_statem.ex:600`: `"do #{module}:#{command} #{value}\n"`). Its caller must pass a validated, JSON-encoded argument.
- Nothing writes a single member today.

**Recorded values.**
- All readings are in the `readings` hypertable: one-day chunks, compressed after a day, segmented by `parameter_id`, ordered by `timestamp DESC, id DESC`, with an index on `(parameter_id, timestamp)`.
- `SecNodes.latest_readings/1` gets the newest reading of many parameters in one lateral-join query.
- `Reading.Storage.raw_value/1` turns a row back into the node's value. Errors are not recorded (`NodeDBWriter` subscribes to value updates only).
- A reading's `timestamp` is the node's `t`, with microsecond precision. A rarely changing parameter is reported with the `t` of its last change, which is often before the session started.
- `RecordingSpan`s carry the server's wall-clock time. `PlotDB.Gaps.gaps/4` (`@doc false`) turns span tuples into gaps, ending with an open `[last_end, nil]` gap; its stale-span rule (`span_end/4`) is private. Sessions recorded before spans existed have none.
- A session (`SecNode`, `uuid`) has its own `Parameter` rows, so parameter ids are per session.

## Goals / Non-Goals

**Goals:**
- One body renders live and recorded state. The two pages differ only in where the value map comes from and whether writes are enabled.
- Matching and resolving are pure functions of the stored description. The Systems page, the live view, the historical view and the node header links share them.
- Nothing a view or a node supplies can make the dashboard, the node browser or recording fail. A broken view can only fail its own page.
- The server decides what a page may write. A browser event can never address anything the view doesn't declare.
- Reading a past state costs O(parameters the view reads) per chosen time, measured on compressed multi-day data (task 5.4).

**Non-Goals:**
- Reusing the card routing (`card_param` etc.) in views (proposal, Out of scope).
- A client-side replay of the state.
- Generic "any parameter of any module" views.

## Decisions

### 1. The view contract: an optional `view/1` returning a struct

`SecantServiceWeb.SystemDefinition` gets `@callback view(version) :: SecantServiceWeb.SystemView.t() | nil`, listed in `@optional_callbacks`.

`SecantServiceWeb.SystemView` (its own file):

```elixir
%SystemView{
  required: %{role_path => [param]},     # must resolve, with these parameters
  optional: %{role_path => [param]},     # read when present
  commands: %{role_path => [command]},   # the commands the body may run (default %{})
  body: (assigns -> Rendered.t())        # a 1-arity function component
}
```

A role path is role names joined by `.` (`"current"`, `"X.current"`). RFC-104 role names are identifiers, and `resolve` skips node-supplied role names that contain a `.`.

- **Optional, not required.** Otherwise every existing definition would fail the load check or raise `UndefinedFunctionError`. The registry calls `Code.ensure_loaded?/1` before `function_exported?/3`, as `definition?/1` already does.
- **Per version**, like `roles/1`.
- **Declared parameters and commands.** They:
  - bound the historical query to what the body shows;
  - decide which live readings cause a re-render;
  - define everything the page may write or run (Decision 6).

  A `status` widget needs `status` declared, like any other parameter.
- **Load check.** `Build.check_definition/2` checks `view/1` for each listed version when it is exported:
  - nil, or a `%SystemView{}`;
  - role paths are strings with non-empty segments;
  - lists of strings;
  - a 1-arity function body.

  Breaches name the definition and the version. The existing `call/3` try/catch covers a raising `view/1`.

*Alternatives:*
- A separate `SystemViewDefinition` behaviour: rejected, because it would need a second discovery path and precedence order.
- A `use` DSL: rejected by the project rules.

### 2. Resolving declared role paths, and matching whole systems

**Resolving.** `SecantService.Systems.resolve(node, local_name, role_path)` returns `{:module, name}`, `{:system, local_name}` or `:error`. It is pure and total, and walks **only the declared path**, segment by segment:
- a segment naming a module must be the last one;
- a segment naming another entry continues in that entry;
- module names win over local names, as in `bindings/1`;
- a path that enters an entry it already passed through is refused (`:error`). Visited entries are tracked per path. A declared path is finite, so no depth limit is needed.

Two aliases of one subsystem resolve independently, because nothing is enumerated or marked visited across paths. It reuses `entries/1` and the name normalisation of the bindings code.

**Matching.** `SecantServiceWeb.Systems.views(node)` returns `%{local_name => view_match}` for every entry that has a view:

```elixir
%{local_name:, system:, version:, description:, definition: module,
  modules: %{role_path => %Module{}},
  reads: %{role_path => [param]},       # required ∪ present optional
  commands: %{role_path => [command]},  # declared ∩ existing on the module
  plots: %{role_path => plot_spec | nil}} # the plot of the role path's own role definition
```

- For each entry (all entries, subsystems included), it tries the definitions in `configured/0` order. A definition matches when:
  - its `system()` equals the entry's name;
  - the version is in `versions()`;
  - `view(version)` is non-nil;
  - every required role path resolves to a module that has every required parameter.

  The first match wins.
- **No body in the match.** A match carries `definition` and `version`, never the body function. Pages fetch the body at render with `Systems.view_body(match)`, which calls `definition.view(version).body`, like `Systems.card/1`. A page process therefore never holds a function from an old module version after reloads.
- **Total.** Calls into `view/1` run inside `try/rescue/catch`. A raising definition counts as no match and logs a warning.

A node's matches are computed once per description, keyed by session uuid.

### 3. One value map; the body reads from it

The view pages keep `values: %{{role_path, param} => processed | nil}`, in exactly `process_data_report/3`'s shape with **atom-key qualifiers** (`%{t: unix_seconds}`, a float with microseconds, as live `t` is).

- **Live:** filled from `get_snapshot/1`, then from `{:value_updates, …}` batches.
- **Historical:** filled from readings at the chosen time. Each one becomes `process_data_report(param, [Storage.raw_value(r), %{t: seconds}], datainfo)`, wrapped so that a malformed stored `status` gives an error-like `%{error_report: ["InternalError", "unreadable recorded value", %{}]}` instead of raising.

The body is called as a function component with one assign, `sys`, a `SecantServiceWeb.SystemView.Context`:

```elixir
%Context{system: %{local_name, system, version, description}, modules:, reads:, commands:, plots:,
         values:, mode: :live | :historical, writable?: boolean,
         node: %{host, port, uuid}, at: DateTime.t() | nil,
         writes: %{target => state}, drafts: %{target => %{text: String.t(), error: String.t() | nil}},
         location: String.t()}
```

Every widget takes `sys={@sys}`, plus `role`, `param` and an optional `path`.

**Re-rendering.**
- Applying a batch is a pure function, `apply_batch(values, index, batch)`, that returns `{:changed, values}` or `:unchanged`. Values are compared without the `t` qualifier, as `NodeValues.value_update/5` does. `index` maps `{module, param} => [role_path]`, since a module can play two roles.
- `:unchanged` returns the socket without an assign, so nothing renders (spec *Parameter not read*; tested on the pure function).
- On `:changed`, `sys` is a new assign, and every widget re-renders. LiveView's change tracking works per assign, not by comparing output, so on its own every dynamic derived from `sys` would be re-sent, changed or not.
- Two measures keep the diff to what changed, without changing the widget API:
  - the page calls the body with its own change tracking of `sys` (`SystemView.body_assigns/1`), not with `__changed__: nil`. Pages re-mount on definition reloads, so a changed body still renders in full;
  - each widget computes its assigns with `Widgets.derive/2`. When only `sys` changed, it computes them from the previous `sys` too, which LiveView keeps in `__changed__`, and marks only the ones that differ. Widget templates read `sys` only through these assigns.
- **Measured** (task 7.1, the sim's gas dosing view: 27 valves, 10 MFC rows, 2 back-pressure controllers, about 140 widgets): before these measures, 26 kB per update; after, 185 B, the two changed pressure values. A single-MFC view sends 228 B.

*Alternatives:*
- Reusing `ParameterValueDisplay` and routed ids: rejected. It reads `NodeTable` on mount, shows whole parameters only, and needs per-member routing.
- Rendering in JS: rejected, because it would be a second renderer.

### 4. Value paths: one pure module for live and stored shapes

`SecantService.ValuePath` (core, pure, total):
- `parse("valves.v3")` gives `["valves", "v3"]`. A numeric segment is an index for tuples and arrays. `NodeControl`'s `f0` tuple form is accepted too.
- `info(datainfo, path)` gives `{:ok, member_datainfo}` or `:error`. It walks the **datainfo only**, so validating a write never needs the current value.
- `get(value, datainfo, path)` gives `{:ok, member_value, member_datainfo}` or `:error`:
  - struct members are read by string key, or by the atom key whose `Atom.to_string/1` equals the name, creating no atoms;
  - tuple and array elements are read by index;
  - a mismatch gives `:error`, which widgets show as missing.
- `stringify(value)` is a JSON round trip, `value |> Jason.encode!() |> Jason.decode!()`. It normalises a live value to string keys.
- `put(value, datainfo, path, new)` gives `{:ok, updated}` on a stringified value.
- `partial(datainfo, path, new)` gives `{:ok, branch}` when every struct level along the path lists all its siblings in `optional`. Otherwise, and through any tuple or array, it gives `:full`.

`Trace.extract/3` is not changed.

### 5. The widget kit

`SecantServiceWeb.SystemView.Widgets` holds function components only, in daisyUI with the theme's semantic colours:

| Widget | Shows | Writes |
|---|---|---|
| `sv_value` | value + unit via `ValueFormat` on the member datainfo; error as `cls: msg`; `—` when none | – |
| `sv_status` | status colour and text from `stat_color`/`stat_string` (`status` must be declared) | – |
| `sv_input` | a form whose field is rendered from `sys.drafts[target]` | the typed value |
| `sv_toggle` | a switch for a bool or a two-member enum | the other state |
| `sv_choice` | a select of the enum's members | the chosen member |
| `sv_command` | a button, plus an argument field when the command takes one (draft as for `sv_input`) | `do module:cmd arg` |
| `sv_plot` | `HistoryDB` for the role's module, with the role's plot spec if it matches a role definition | – |
| `sv_svg_text` | `<text>` with `sv_value`'s text | – |
| `sv_svg_state` | `<g>` with `data-state` (and `data-on` for a bool or two-member enum) and a state class, with a slot for the drawing | toggles when writable |

- **Ids.**
  - A widget's DOM id is `location`, then the role path, parameter and path, each **hex-encoded** and joined with `-`. Encoding cannot collide, and the result is always a valid id.
  - `location` is `"sv-" <> uuid <> "-" <> hex(local_name)`.
  - A body that shows the same target twice passes `key="…"`, which is appended.
- **Text** is interpolated only with HEEx `{…}`, never `raw/1`.
- **`sv_plot`.** It names **only a role**, no parameter: it is exempt from the declared-parameter rule and does not add to `reads`. Its `HistoryDB` loads and updates the plot's own parameters, which is also why a long array is better shown here than declared. One plot per role. Its id is `"svplot-" <> uuid <> "-" <> hex(role_path)`, so a role cannot be plotted twice in one view. It mounts `HistoryDB` with the role's module, `plot_spec: sys.plots[role]`, and a `class`. The plot spec is resolved **per role path**: the role's terminal entry (the system the last segment belongs to) takes the first definition in `configured/0` order whose name and version match, that has a role definition for the last segment, and whose required parameters the module has, exactly as `role_match/3` does on the dashboard. That role definition's `plot()` is used. A module that fills two roles with different role definitions therefore gets each role's own plot.
  - In a live view, each `{module, param, report}` of a `plot_data` batch is sent to the plot ids of every role path of that module, one `send_update` per reading, as the dashboard does. `{:recording, …}` is forwarded to every plot of the view.
  - In a historical view it mounts with `plot_mode: :historical`, and the plot follows the chosen time (Decision 8, *Plots*).
- **Disabled state.** Writing widgets are disabled when `sys.writable?` is false, or when the parameter is `readonly`. The server enforces both again (Decision 6).

### 6. Writes and commands are handled by the view page, checked server-side

The view page receives three events: `"sv_validate"` (input change), `"sv_write"` (`role`, `param`, `path`, `value`) and `"sv_command"` (`role`, `command`, `arg`). Handling a write or a command:

1. **Authorise.** The page rejects the event, sending nothing and logging at debug level, unless all of these hold:
   - `writable?` holds: the node is connected and initialised. As on the dashboard, a paused node still takes writes. Whole-value writes read the current value fresh from the node (step 3), so a paused node's stale cache doesn't matter;
   - the role is in `reads` with that parameter, or in `commands` with that command;
   - the parameter is not `readonly`;
   - `ValuePath.info/2` accepts the path (any path that fits the datainfo of a declared parameter is allowed);
   - the module comes from `modules`, never from the event.
2. **Validate the member.** The page decodes the typed value with the target's type, using `NodeControl.decode_input/2` (made public; it reads plain text for string targets), and validates it with `validate_against_datainfo/2` on `ValuePath.info`'s datainfo. A failure is stored as the draft's error, in `drafts[target] = %{text:, error:}`, never in `writes[target]`, which holds only the send state (`{:pending, ref}`, `{:ok, summary}`, `{:error, msg}`). An invalid edit while a write is pending therefore leaves that write's ref alone. `sv_validate` does the same.
3. **Build the payload** (`NodeControl.member_payload/4`, run inside the send `Task` of step 5, after the lock and the first session check):
   - `ValuePath.partial/3` → `{:ok, branch}` sends the branch.
   - Otherwise the task **reads the current value fresh from the node** with `NodeStatem.read/3` (a SECoP `read module:param`), through an injectable `read_fun`. It stringifies the reply's value, `put`s the member, and validates the **whole outgoing value** with `validate_against_datainfo/2` on the parameter's datainfo.
   - Not the client's cached table: after a description change it keeps reports of parameters whose names survive (`NodeTable.prune/2`), and after a reconnect it can still hold pre-disconnect values.
   - A failed read or an error reply gives `{:error, :unknown_current}`. A value that fails validation gives `{:error, {:invalid_current, msg}}`. Neither is sent.
4. **Commands.** `arg` is decoded as JSON and validated against the command's `argument` datainfo. A command without an argument takes none. The result is re-encoded with `Jason`, so no raw browser text ever reaches the protocol line.
5. **Send.**
   - The page claims `InFlight` with the dashboard's keys: `{:set, host, port, module, param}`, and `{:cmd, host, port, module, command}` for commands. Like the dashboard, it never locks `stop`, which must always go through. `InFlight` lives in the page process, so it serialises the writes of one page only. A dashboard tab and a view tab, or two clients, can still write one parameter concurrently, which is the read-modify-write risk below.
   - It records `writes[target] = {:pending, ref}` and `locks[key] = ref`, and schedules `{:sv_write_timeout, target, key, ref}` after the write timeout: app env `:system_view_write_timeout_ms`, default 30 000, so tests can shorten it.
   - The `Task` body is wrapped in `try/catch`, as `ParameterValueDisplay.start_change/4` does, so that a result always comes back. It **checks the session** before the fresh read (if any) and again right before the change:
     - the services' uuid (`SecantService.NodeSupervisor.running_uuid/1`, a non-blocking Registry read) must equal the page's uuid;
     - so must **this node's** client state. It is read like `NodeManager.fetch_node_state/1` does: a Registry lookup of the node's `NodeStatem`, then `:gen_statem.call(pid, :get_state, 2_000)` with exits caught, never `get_active_nodes/0`, which calls every node and can hang on one in its handshake. Its uuid must equal the page's, and it must be `:initialized`.

     `NodeStatem` adopts a new description's uuid, and accepts writes, before `NodeManager` restarts the services, so checking the services alone is not enough. No answer, or no `NodeStatem` registered for the node, means "not connected": nothing is sent.
   - **Ownership.** Right before sending, the task asks the page whether it still owns the write: `send(page, {:sv_may_send, key, ref, self()})`, then a `receive` with a 1 s timeout. The page answers `true` only while `locks[key] == ref`. A task whose write timed out, and was perhaps already retried, therefore sends nothing.
   - It then sends the `Jason`-encoded payload through `NodeStatem.change/4` or `execute_command/4`.
   - The task replies with `{:sv_write_result, target, key, ref, result}`.
     - The result is applied only if `writes[target]` is still `{:pending, ref}`.
     - `InFlight.release(key)` runs only if `locks[key] == ref`, so a late reply never clears a newer write or frees a newer write's lock.
     - The timeout message does the same for a still-pending `ref`, so a retry after a lost reply is not refused for the rest of the lock's lifetime.
   - **Residual races.** Closing either needs `NodeStatem` to check an expected uuid or connection generation with each request, a `secant_client` change that is out of scope. The dashboard has the same windows today.
     - A description change between the last check and the send still reaches the new session.
     - A reconnect with an unchanged description keeps the uuid, so if the node disconnects and reconnects between the fresh read and the change, both checks pass. The whole value then carries members read before the reconnect.

**Why one lock per parameter.** The claim key is per parameter, not per member, on purpose: two whole-value member writes to one struct would race, and the second would undo the first.

**Read-modify-write.** A whole-value member write is not atomic across clients: another client's change between our fresh read and the node applying ours is overwritten. Schemas that want safe member writes mark members `optional`. The widget then shows the node's reply and its reported value.

**Write state** (`writes` for sending, `drafts` for typed text and its validation error) lives in the page, not in per-widget components. Drafts are rendered back as `value=`, so a value batch landing while focus moves to a Set button does not clear the field.

### 7. Pages and routes

The routes go in the existing browser scope:
- `live "/systems", SystemsLive.Index`;
- `live "/systems/:node/:local_name", SystemsLive.Show`;
- `live "/browse/node/:uuid/systems/:local_name", NodeBrowserLive.System`.

Links are built with `~p`, which percent-encodes segments, so any local name stays one path segment. `Layouts.app` gets a *Systems* nav entry.

**`SystemsLive.Index`**
- Subscribes to `Topics.node_services()` and `Topics.system_definitions()`.
- Lists the nodes from `SecantService.NodeSupervisor.list_node_id_services/0` and reads each one's description with `NodeValues.get_node_db/1`: one call per node on mount, and one on each `node_services_ready` / `node_services_stopped` for that node.
- On `system_definitions` it re-matches the descriptions it holds, with no node calls.
- It lists all entries of `tree/1` (subsystems marked) with their `views/1` result.

**`SystemsLive.Show`**
- `:node` is parsed with `Topics.parse_node_address/1`, the dashboard's `parse_node_param/1` moved there.
- Mount follows the dashboard's order:
  1. subscribe to `processed_values`, `plot_data`, `"secop_conn_state"`, `"state_change"`, `node_services` and `system_definitions`;
  2. take the `get_snapshot`;
  3. run `views/1` and build the role index.

  The initial `writable?` (connected and initialised) comes from this node's client state, read as in Decision 6 step 5, never from `get_active_nodes/0`.
- It handles:
  - value and plot messages (Decisions 3, 5);
  - `{:node_services_ready, node_id, uuid}` for its node, **whenever its uuid differs, including from nil**: services that were still starting when the page opened recover too;
  - `conn_state` / `state_change` for `writable?`;
  - `{:system_definitions, _}`: navigate in place, since the body is fetched at render anyway, so a re-mount is enough;
  - `sv_write_result` and `sv_write_timeout`.
- The header links to `/browse/node/<uuid>/systems/<local_name>`.

**`NodeBrowserLive.System`**
- Loads the session with `SecNodes.get_sec_node/1`, then `views/1` and the timeline (Decision 8).
- `handle_params` reads `at`, quantised to milliseconds, and clamps it.
- `{:system_definitions, _}` navigates to the same path with the page's **current** `at` (not the URL's, which lags during playback).

**Following definition loads everywhere.**
- The dashboard's and the node browser's re-mount condition becomes "the node declares any `systems` entry" (`systems.tree != []`) instead of "has module bindings". A view-only system with no role definitions then follows loads too.
- The node header links come from `views/1` and must follow too.

**Node header links.** `SystemLinks.node_systems/1` gets `view_paths` (`local_name => path`): live paths from the dashboard, historical ones from the node browser, computed with their existing per-description systems assign.

### 8. The historical state and the timeline

**State at time T.**
- `SecNodes.latest_readings(parameter_ids, at: t)` adds `r.timestamp <= ^t` to the existing lateral join's inner query. The default (no option) stays unchanged.
- There is **no lower bound**: parameter ids are per session, and a session start taken from spans would drop readings stamped by the node before the server started recording.
- `t` is the end of the chosen millisecond (`+ 999 µs`), so a reading at 10:00:00.0005 is included at 10:00:00.000.
- Every read is bounded, also at the end of the timeline. The end is at least the last reading (below), so a node whose clock runs ahead still shows its newest readings there (spec *Node clock ahead*). Readings stamped after the timeline's end are never shown.
- A reading counts by its own time stamp, also when skew puts it inside a server-time gap. The gap mark is advisory.

**Session range and gaps.**
- `RecordingSpan` gets a read action `for_session`, sorted by `started_at`.
- `Gaps` exposes `from_spans(spans, now)`: public and documented, built from `gaps/4` and `span_end/4` as they are. It returns `{covered, gaps}`. `covered` is the first span's start and the last span's end under the stale rule (its `ended_at`, `alive_until` if stale, or `now` if open). `gaps` are the closed gaps between spans. The open trailing gap is dropped; the page re-adds it as `[covered end, timeline end]` whenever the timeline's end lies after the covered end, which happens when a reading stamped after the last span's end extends the timeline (node clock ahead). The stretch is then marked and skipped by playback. Because gaps are half-open, the cursor at the timeline's end is not inside it.
- At mount the page reads the last reading of each of the view's parameters: one unbounded `latest_readings/1` query, whose result is also the end state.
- Gaps are `[g0, g1]` pairs in epoch ms everywhere (`from_spans/2`, `History.advance/3`, `data-gaps`), and **half-open**: a time `t` is in a gap when `g0 <= t < g1`. The `reason` element of `gaps/4` is dropped.
- The timeline **starts at the first span's start**. It does not start at the first reading: a rarely changing parameter stamped at node boot, or a bogus 1970 stamp, would stretch the track. Readings stamped before that start are still found, because the state query has no lower bound.
- The timeline **ends at `max(covered end, last reading)`**, so a node clock ahead of the server's stays reachable.
- Sessions without spans start at their first reading (one more lateral `ASC LIMIT 1` query), end at their last, and have no gaps. A session with neither spans nor readings shows that it has no recorded data and no timeline.
- The range is fixed when the page loads. A session still recording is shown up to that moment; reloading extends it (proposal, Out of scope).

**Reading states without starving (spec *Scrubbing*, *Playback*).**
- The page keeps `wanted` (the requested time), `shown` (the time of the applied state) and `reading` (the time being read, or nil).
- A request (scrub event or playback tick) sets `wanted`. If nothing is being read, it starts `start_async(:state, …)` for `wanted`.
- When a read finishes, its state is **always applied** and the cursor shows its time. Then, if `wanted != shown`, the next read starts for `wanted`.
- So a slow database lowers the frame rate during a drag or playback, but the view keeps moving. Exactly one read runs at a time, and every read is started for the newest `wanted`. Once requests stop, the last applied state is the last requested one.
- A failed read (`{:exit, _}`) clears `reading` and keeps the shown state. If `wanted` differs from the failed time, for example a release that landed during the read, it starts a read for `wanted`. Otherwise it starts nothing. A failed time is never retried by itself, so a persistent database error can't cause a retry loop.
- `read/1` is injectable for tests.

**Timeline component.** `SecantServiceWeb.SystemView.Timeline` is a function component with a colocated hook `.SystemTimeline`.
- The track has `phx-update="ignore"`. LiveView still merges `data-*` attributes on ignored elements and calls `updated()`.
- The server renders `data-start`, `data-end`, `data-at` and `data-gaps` (JSON, epoch ms). The hook draws the track, the gaps and the cursor from them.
- The hook handles pointer and keyboard input (arrows 1/200 of the range, Page Up/Down 1/20, Home/End). During a drag it pushes `"scrub"` at most every 100 ms, then one `"scrub_end"`. It ignores server `data-at` updates while dragging, so the cursor doesn't jump back.
- It formats the cursor time in the browser's locale. The server uses ISO UTC.
- `"scrub_end"` and stopping playback call `push_patch(…?at=…, replace: true)`. `handle_params` does nothing when the quantised `at` equals `wanted`. After `"scrub_end"` with a read still running, the patch is then not taken for a new request.
- The hook's pure parts (position ↔ time, keyboard steps, gap layout) live in `assets/js/system_timeline.mjs`. The colocated hook imports it as `@/js/system_timeline.mjs` (esbuild's `--alias:@=.`; a relative path from `_build` does not resolve). It is tested by `system_timeline.test.mjs`, which is added to the `node --test` list in `.github/workflows/ci.yml`.

**Playback.**
- State: `playing: nil | %{speed, t0_mono, at0}`.
- A tick every 250 ms computes the target as `History.advance(at0, speed × (now_mono − t0_mono), gaps)`. This pure function walks forward from `at0` through **recorded time only**: the elapsed amount is consumed outside gaps, and every gap on the way is skipped. The target therefore never depends on `shown` or on read latency, never moves backward, and lands where uninterrupted playback would, however many gaps a step crosses.
- At or past the end, playback stops at the end.
- Only a scrub re-bases `at0` and `t0_mono`, at the new time, keeping the speed.
- The tick interval and the clock are injectable.

**Plots.**
- Each read the page applies sets `sys.at` (Unix ms) and pushes `"sv-cursor"` with `%{at: ms}`. `sv_plot` wraps the plot in an element with `data-sv-cursor`, which marks the plot as a system view's and gives a plot that loads later its starting time. `HistoryDB` is unchanged.
- The chart hook (`assets/js/charts/cursor.mjs`, pure parts tested in `cursor.test.mjs`) reacts only on a historical plot inside `data-sv-cursor`. It draws the line as one series per time axis with a `markLine` (struct plots have one axis per field), after the gap regions, and moves it with a patch by series id.
- Following: the window is `followWindow(at, width, full)`, centred and shifted to stay inside the overview's extent, or none when the whole session fits. It is applied with a `dataZoom` action. The width starts at 20 minutes and becomes the visible width after any zoom the user makes (wheel, slider, box zoom, reset); the hook tells its own zoom actions apart with a flag.
- The window's readings come from the existing detail fetch (`fetch-chart-window`), which asks for the window with half its width of margin on each side and skips the request when the loaded detail covers it. A user's zoom waits 250 ms before fetching; a cursor move fetches at once unless a fetch is still loading, because playback moves the window every 250 ms and the wait would never end. At 60× with a 20-minute window that is one fetch about every 10 seconds.

### 9. Isolation

- A view body runs only in `SystemsLive.Show` or `NodeBrowserLive.System`. A raise crash-loops only that page.
- The Systems page renders no bodies.
- The dashboard and the node browser only call `views/1`, which is total.
- Recording processes are untouched.

### Query count and payload on a long recording

P is the number of parameters a view reads (`reads`).

**Live view.**
- No database queries for values. Mount makes one `get_snapshot` call.
- Each `sv_plot` costs a dashboard module plot.
- Per batch, the body re-renders if any read parameter changed. The payload is every `sys`-derived dynamic (Decision 3), at most 4 times a second.

**Historical view, mount.**
- `get_sec_node` loads the session with its modules, parameters and commands: a handful of queries, as the node browser does today.
- 1 query for spans.
- 1 unbounded latest-readings query over P, which is also the end state (plus 1 first-reading query for sessions without spans).
- 1 state query when `at` is given.
- Each `sv_plot` loads as the node browser's module plot does.

**Historical view, per chosen time.**
- 1 query: a lateral join with P probes, each `ORDER BY timestamp DESC, id DESC LIMIT 1` with `timestamp <= T` on one parameter's segment.
- A parameter that changed recently is found in the chunk containing T. One that hasn't changed for d days walks back over up to d one-day chunks; on compressed chunks, segment min/max metadata lets it skip batches.
- This is **verified, not assumed**. Task 5.4 runs `EXPLAIN (ANALYZE, BUFFERS)` on a test database with 21 compressed one-day chunks and 30 parameters: 25 with a reading every 10 s (about 4.5 M rows), and 5 that last changed on day 1. T is on day 20. The acceptance criteria are:
  - execution under 100 ms;
  - shared buffers touched under 2 000;
  - decompressed rows under 30 000, so no parameter decompresses more than its chunk around T, plus metadata-only skips.

  The mount's unbounded and first-reading queries are measured the same way. If it fails, the fallback is to read the parameters that haven't changed for long separately, with an index-only `max(timestamp)` probe. That is decided in that task, without changing the specs.

  **Measured** (task 5.4, `mix test --only timescale_bench`, test database with TimescaleDB, all 21 chunks compressed): the state at day 20 took 1.3 ms and 371 shared buffers; the mount's newest-readings query 16.4 ms and 381 buffers; its first-readings query 2.8 ms and 173 buffers. The decompression nodes returned about 30 rows in total (EXPLAIN's `Actual Rows`, the rows they output; the plan does not report decompressed batches). The fallback is not needed.
- Requests are capped at 10 per second while scrubbing (the 100 ms hook throttle) and 4 per second during playback, with one read in flight per page.

**Payload.**
- Database → server: P readings per query. A view that declares a long array pays for it on every query; the `SystemView` docs say so and point to `sv_plot`.
- Server → browser: the re-rendered dynamics plus the timeline's `data-at`.

### Database

No migration. `latest_readings/2` adds an upper bound to an existing query on the existing `(parameter_id, timestamp)` index. `RecordingSpan.for_session` uses the existing `[:sec_node_id, :started_at]` index. Hypertables, compression and continuous aggregates are untouched, and existing hypertable data needs no change.

## Risks / Trade-offs

- **[Node clock vs. server clock]** Readings carry the node's `t`, spans the server's clock. The state query uses only reading times, and the timeline covers all readings, so values are always the node's own. Gap marks can be off by the skew, as the plots' gap breaks already are. Documented in the `SystemView` moduledoc.
- **[Read-modify-write of a struct]** A whole-value member write can overwrite a concurrent change by another client (Decision 6). Schemas can avoid it with `optional`. The widget shows the reply and the node's reported value.
- **[Long arrays declared in a view]** They make every historical query heavy. Documented, with `sv_plot` as the alternative.
- **[A view body that raises on some values]** It crash-loops its page for that page's viewers only. Each test system ships LiveView tests rendering its view live and recorded, with malformed values, and `ValuePath` and the value conversion are total.
- **[Re-sending all widget dynamics per batch]** Measured in task 7.1 and fixed by passing change tracking through (Decision 3). A body's own expressions that read `@sys` directly, rather than through widgets, are still re-sent on every update. The `SystemView` docs say so.
- **[A parameter with no reading before the chosen time]** The state query has no lower bound, so for a parameter that never reported (or only reported errors, which are not recorded) its probe looks at every older chunk of the hypertable, of every session. On compressed chunks that is a metadata check per chunk; the task 5.4 benchmark covers 21 chunks and no such parameter, so a database of years is not measured. If it shows, bound the probe by the session's first span.
- **[Playback at 600×]** It shows one state per ~150 s of recording at 4 Hz. Slower speeds and scrubbing show detail.
- **[A reload that fails its checks]** The loader installs a directory's new modules before checking them, and rolls them back if the checks fail. Meanwhile a page rendering `view_body/1` can run the candidate code. Role cards (`Systems.card/1`) have the same exposure today. Accepted: the window is the length of the checks, and a failure there only affects the rendering page.
- **[Atom keys in live structs]** Reads accept both key types. Writes stringify before `put` and validation, so validation and the payload are string-keyed.

## Migration Plan

Nothing to migrate. With no definition giving a view, the Systems page lists systems without views, and the only other change is that pages also re-mount on loads for view-only systems. Rollback is reverting the code. Directory definitions using `view/1` load in older versions, which never call it.
