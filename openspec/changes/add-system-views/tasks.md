# Tasks

## 1. View contract, resolving and matching

- [x] 1.1 Add the `SecantServiceWeb.SystemView` struct (`required`, `optional`, `commands`, `body`) in its own file, with a typespec and moduledoc. The moduledoc covers:
  - role paths (`"X.current"`);
  - that declared parameters and commands bound what is read and what may be written or run;
  - the advice against declaring long arrays (use `sv_plot`);
  - the node-clock caveat from design.md *Risks*.

  Add `@callback view(version)` to `SecantServiceWeb.SystemDefinition` under `@optional_callbacks`, and extend its moduledoc example with a view. In `system_role.ex`, replace the "system views will reuse it" sentence: views use the widget kit, not card bodies. Verify with `mix compile --warnings-as-errors`.
- [x] 1.2 Add `SecantService.Systems.resolve/3` (design.md Decision 2). It walks one declared role path segment by segment, lets module names win over local names, refuses a path that revisits an entry (visited entries tracked per path), skips role names containing `.`, and is total on malformed input. In `test/secant_service/systems_test.exs`, test:
  - *Role of a subsystem*, *Path through a module*, *Two roles to one subsystem* and *Cycle*, including `a → b → a → module` alongside unrelated entries;
  - a non-map `systems` value;
  - string-key (stored) and atom-key (transformed) descriptions giving equal results.

  Verify the file passes.
- [x] 1.3 Add `SecantServiceWeb.Systems.views/1` and `view_body/1` (Decision 2), using `configured/0` order. Matching checks required roles and parameters, keeps only the present optional reads in `reads`, intersects `commands` with the module's commands, adds `plots` resolved per role path (Decision 5), and keeps no body in the match. A raising definition is rescued and logs a warning. Calls are guarded by `Code.ensure_loaded?/1` and `function_exported?/3`. Verify with `mix compile --warnings-as-errors`.
- [x] 1.4 Add test systems with views in `test/support/systems/`, one module per file, outside the discovery namespace as today:
  - **`TestPowerSupply` v0**, add a view. It requires `current` with `value`, `target` and `status`; reads optional `voltage` and `power` with `value`; declares command `stop` on `current`; has a body with `#sv-body`.
  - **New `TestGasManifold` v0.** It has **no role definitions** (`roles(0)` returns `%{}`), but its view requires the role `manifold` with two parameters:
    - `valves`, a struct of bools whose members are all optional;
    - `value`, a struct of `pressure` and a nested non-optional `valves`.

    The body draws the valves as an SVG diagram.
  - **New `TestVectorMagnet` v0**, a view reading `X.current` and `main.current`.
  - **New `TestRaisingView`**, whose `view/1` raises.

  Extend `test/secant_service_web/systems_test.exs` with every scenario of `system-views` *Matching a system to a view* and *Matching never fails*, and with `system-module-cards` *Definition with a view and no roles*. Verify the file passes.
- [x] 1.5 Extend `SecantServiceWeb.Systems.Build` to check `view/1` for each listed version when it is exported (Decision 1), with errors naming the definition and the version. Add a fixture directory case to the loader tests for the *Malformed view* and *Definition without views* scenarios of `specs/runtime-system-definitions/spec.md`. Verify that the loader tests pass and that `SecantService.Release.systems_check/1` (the testable function behind `check_systems/1`, which halts the VM) accepts `test/fixtures/systems_sample` in `release_test.exs`.

## 2. Value paths and member writes

- [x] 2.1 Add `SecantService.ValuePath` with `parse/1` (dotted paths, also `f0` tuple segments), `info/2`, `get/3`, `stringify/1`, `put/4` and `partial/3` (design.md Decision 4). It must be total and create no atoms. In `test/secant_service/value_path_test.exs`, test:
  - struct, tuple and array paths;
  - live atom-key and stored string-key values;
  - `info/2` without a value;
  - mismatched shapes giving `:error`;
  - `partial` with all-optional, partly optional and nested levels, and through a tuple.

  Verify the file passes.
- [x] 2.2 Add `NodeControl.member_payload/4` (Decision 6 step 3), with an injected `read_fun`. It returns `{:ok, value}`, `{:error, :unknown_current}`, `{:error, {:invalid_current, msg}}` or `{:error, {:invalid, msg}}`. A whole-value write reads the current value through `read_fun`, stringifies it, `put`s the member, and validates the **whole** outgoing value. Unit-test:
  - every *Writing a single member* scenario;
  - *Invalid sibling in the latest value*;
  - an atom-keyed live value whose whole-value write validates;
  - an out-of-range member.

  The default `read_fun` is `NodeStatem.read/3`, a fresh SECoP read; a failed read or an error reply gives `:unknown_current` (Decision 6 step 3). Make `NodeControl.decode_input/2` public for `sv_input`. Also add `NodeControl.command_payload/2`, which decodes, validates and re-encodes a command argument, and test it with *Command argument with a line break*. Verify the tests pass.

## 3. Widget kit

- [x] 3.1 Add `SecantServiceWeb.SystemView.Context` (Decision 3) and `SecantServiceWeb.SystemView.Widgets` with:
  - `sv_value` and `sv_status`;
  - `sv_input`, `sv_toggle`, `sv_choice` and `sv_command`. The disabled rules come from *When writing is disabled*, the write state from `sys.writes`, the drafts from `sys.drafts`;
  - `sv_svg_text` and `sv_svg_state`;
  - `sv_plot`.

  Build DOM ids with the hex rule of Decision 5, with an optional `key`, and never use `raw/1`. Load the `daisyui` skill first. Document each widget's attrs. Verify with `mix compile --warnings-as-errors`.
- [x] 3.2 In `test/secant_service_web/components/system_view_widgets_test.exs`, render the widgets with `rendered_to_string` from a hand-built `Context`, and cover:
  - member with unit, error reading, no value, missing role and path into a number;
  - *Busy module* for `sv_status`;
  - `sv_choice`'s options, and `sv_command` with an argument field;
  - disabled states (historical, disconnected, read-only);
  - pending, accepted and error feedback, a draft rendered back into an input, and a draft with a validation error shown next to it;
  - an SVG state group's `data-state`;
  - a `<b>x</b>` string value rendered as text in HTML and SVG;
  - ids that stay distinct for targets differing only in `.` versus `:`;
  - the same body rendered from a live (atom-key) and a stored (string-key) value map, giving the same output.

  Verify the file passes.
- [x] 3.3 Add `Widgets.present?/2` for parts of absent devices (spec *Parts of absent devices*). Draw a part of the test power supply view only when its role is there, and test it in the live and historical view tests: the part of the present `voltage` role is drawn, the one of the absent `power` role is not. Check in the browser with a gas analysis view whose three devices are optional.

## 4. Systems page, live view and links

- [x] 4.1 Move the dashboard's `parse_node_param/1` to `SecantService.Topics.parse_node_address/1` and use it from the dashboard. Add the three routes (Decision 7) and a *Systems* nav entry (`active: :systems`) in `Layouts.app`. Verify that the existing dashboard tests pass.
- [x] 4.2 Add `SystemsLive.Index` (Decision 7). It lists nodes from `SecantService.NodeSupervisor.list_node_id_services/0`, and follows `node_services` and `system_definitions`. In `test/secant_service_web/live/systems_index_live_test.exs`, using the fake-node setup of `system_card_test.exs`, test:
  - *Two nodes with systems*, *No systems* and *Node connects*;
  - *View added in the directory*, using `runtime_systems.ex`;
  - *Malformed systems*;
  - *Subsystem with its own view*, as it shows on the page.

  Verify the file passes.
- [x] 4.3 Add `SystemsLive.Show` (Decision 7):
  - mount: all subscriptions first, then the snapshot, then `views/1` and the role index;
  - value batches through a pure `apply_batch/3` (Decision 3);
  - `plot_data` readings routed to the plots of every role of their module, and `{:recording, …}` to every plot of the view;
  - re-match on `node_services_ready` whenever the uuid differs, including from nil;
  - `writable?` (connected and initialised) from this node's bounded client-state lookup (Decision 6 step 5) at mount, then from `conn_state` / `state_change`; another node stuck in its handshake must not delay the mount (tested);
  - navigate in place on `system_definitions`;
  - the header with a link to the historical view.

  Unit-test `apply_batch/3` for *Parameter not read* (`:unchanged`), for a reading that changes only `t` (`:unchanged`), and for a module in two roles. Test that a module filling two roles with different role definitions gets each role's own plot spec. In `test/secant_service_web/live/system_view_live_test.exs`, test:
  - *Opening a live view*, *Unknown system* (all three cases) and *Services still starting*;
  - *Value changes*;
  - *Node reconnects with a new description* and *Node disconnects*;
  - *View body changed*;
  - *From the live view into history*;
  - *Live plot in a view*, with a recording break forwarded;
  - *A failing view body*: the dashboard of the same node still renders.

  Verify the file passes.
- [x] 4.4 Handle `"sv_validate"`, `"sv_write"` and `"sv_command"` in `SystemsLive.Show` (Decision 6):
  1. In the page: authorise server-side (declared, not read-only, path fits, `writable?` = connected and initialised). Validate the member, or the command argument with `command_payload/2`. Keep validation errors in `drafts`, never in `writes`.
  2. In the page: claim `InFlight` with the dashboard's `{:set, …}` and `{:cmd, …}` keys, never locking `stop`. Record `writes[target] = {:pending, ref}` and `locks[key] = ref`, and schedule `sv_write_timeout` after `:system_view_write_timeout_ms` (default 30 000).
  3. In the `Task` (body wrapped in `try/catch`), in this order:
     - a session check: the services' uuid, and this node's client state (uuid and `:initialized`, **not** `active`; a bounded call, as `NodeManager.fetch_node_state/1` does);
     - `member_payload/4` with the fresh `NodeStatem.read/3` (whole-value writes only);
     - the session check again;
     - the ownership check (Decision 6 step 5);
     - send the `Jason`-encoded payload.
  4. In the page: handle `{:sv_write_result, target, key, ref, result}`, `sv_write_timeout` and the ownership query, applying results and releasing locks only for the owning ref.

  Extend `test/support/fake_node_statem.ex` to answer `{:read, module, param}`, `{:change, module, param, value}` and `{:do, module, command, value}`: it records each request, replies with a configurable result, and can hold a reply until the test releases it. Extend `system_view_live_test.exs` with it, and test:
  - *Toggling a valve* with all-optional members (branch sent) and with required members (whole value sent, built from the fake node's answer to the fresh `read`, not from a stale value seeded in the client table);
  - *Out of range* and *Invalid sibling in the latest value* (nothing sent);
  - *Node rejects*, *Double click*, *Running a command* and *Typing during updates*;
  - *Forged write to a read-only parameter*, including an undeclared parameter and command, and a member path that does not fit the datainfo;
  - *Stale page after a reconnect*, with the client already on the new uuid while the services still report the old one;
  - an invalid edit while a write is pending leaves the pending write's feedback intact;
  - a reply that never comes (the fake holds it; the timeout set to a few ms in the test): the pending state and the lock clear on the timeout, and a retry is accepted;
  - a late reply across two member targets of one parameter: after the first write times out and the second claims the lock, the first's held reply is released. The test waits for the first task to finish (it monitors the task, started through an injectable starter) before asserting that the late reply clears neither the second's pending state nor its lock, and that a third write is refused until the second completes;
  - an expired write sends nothing: the fake holds the first write's **read** past the timeout, a retry claims the lock, then the read is released, and the expired task sends no `change`;
  - a write to a paused node (`active: false`) is sent, as on the dashboard;
  - another node stuck in its handshake does not delay or abort the write (the session check reads only this node's state).

  Verify the file passes.
- [x] 4.5 Pass `view_paths` to `SystemLinks.node_systems/1` from the dashboard (live paths) and the node browser (historical paths), computing `views/1` alongside the existing per-description systems assign. Change both pages' definitions-reload condition to "the node declares any system" (`systems.tree != []`). Extend `test/secant_service_web/live/system_card_test.exs` and `node_browser_live_test.exs` with:
  - *From the dashboard*, and its node-browser counterpart;
  - `runtime-system-definitions` *View-only system*.

  Verify the files pass.
- [x] 4.6 Add a "System views" section to `README.md`. It covers:
  - how a definition gives a view, with a short example view: a power supply with values, a setpoint input, a `stop` command and a plot, and a manifold valve as an SVG group;
  - member writes and the `optional` rule;
  - what the server refuses;
  - the URLs.

  Verify that the example compiles by placing it in `test/fixtures/systems_sample` and running the loader test.
- [x] 4.7 Collapse subsystems on the Systems page (spec *Subsystems collapsed*): a toggle with the number of subsystems on each entry that contains some, rows hidden until every entry containing them is expanded, the expanded entries kept per page by node address and local name. Test it in `systems_index_live_test.exs`, including that an entry stays expanded when its node's services restart. Check in the browser.

## 5. Historical state

- [x] 5.1 Extend `SecNodes.latest_readings/2` with `at:` (an upper bound only; no lower bound, Decision 8), keeping `latest_readings/1` unchanged. Add a first-reading lookup over parameter ids, for sessions without spans. Add the `RecordingSpan` read action `for_session`, sorted by `started_at`, with a code interface. Load the `ash-framework` skill first, and run `mix ash.codegen --check` to confirm no migration is generated. In a `DataCase` test, with a reading on one day and the chosen time on the next day (so the query walks back across a chunk boundary), and readings at 10:00 and 10:05 within one day, test:
  - *Value set before* and *Nothing recorded yet*;
  - *Reading stamped before recording started*;
  - *Sub-millisecond time stamps*;
  - that a reading of another session is never returned.

  Verify the tests pass.
- [x] 5.2 Expose `PlotDB.Gaps.from_spans/2` (Decision 8). It is built from the existing `gaps/4` and `span_end/4`, and returns `{covered, gaps}` without the open trailing gap. Test it with closed, stale and open spans. Add `SecantServiceWeb.SystemView.History` (pure where possible). It provides:
  - the range: from the first span's start (or the first reading without spans) to the later of the covered end and the last reading;
  - `advance/3`, which walks playback forward through recorded time only (Decision 8 *Playback*);
  - `clamp/2`, which quantises a requested time to milliseconds;
  - the total conversion of readings into the value map, with atom-key qualifiers (`t` as float seconds); a valid stored `status` round-trips to `stat_color` and `stat_string`, and a malformed one gives an error entry;
  - half-open `[g0, g1]` gaps, with the trailing gap re-added whenever a reading extends the timeline past the covered end.

  Unit-test *Session with a gap*, *Old time stamp*, *Nothing recorded*, a session without spans, *Session still recording*, *Time outside the session* (before, after, unreadable), the re-added trailing gap (marked, skipped by playback, and the cursor at the timeline's end not inside it), and `advance/3` across zero, one and two gaps, starting inside a gap, and up to the end. Verify the tests pass.
- [x] 5.3 Add `NodeBrowserLive.System`. It loads the session, `views/1`, the timeline range, and the state (bounded at the chosen time, also at the end). It renders the body read-only, and reads states without starving (Decision 8, with an injectable `read/1`): it applies every finished read, re-reads while `wanted != shown`, and on a failed read clears the slot and reads `wanted` only if it moved on. It navigates in place on `system_definitions` with the page's current `at`. `handle_params` compares against `wanted`. In `test/secant_service_web/live/system_history_live_test.exs`, using stored sessions and readings, test:
  - *Opening a recorded session* and *Session without the system*;
  - *Opening without a time*, *Node clock ahead* and *Cursor in a gap*;
  - *Fast drag over a long session* and *Slow reads while dragging*, with an injected slow reader and `"scrub"` events every 100 ms, asserting that intermediate states are applied and that the final one is;
  - a failing reader: no retry loop, the next scrub reads again, and a release that landed during the failed read is still read;
  - *Historical view keeps its time*.

  Verify the file passes.
- [x] 5.4 Verify the per-time query on compressed data, under the test configuration (never the dev DB). In a tagged test (`@tag :timescale_bench`, excluded by default), build a session of 21 one-day chunks with 30 parameters: 25 with a reading every 10 s, and 5 that last changed on day 1. Compress the chunks as `history_test.exs` does. Run `EXPLAIN (ANALYZE, BUFFERS)` on `latest_readings(ids, at: day 20)` and on the mount's unbounded and first-reading queries, and assert the criteria in design.md *Query count*: under 100 ms, under 2 000 shared buffers, and under 30 000 decompressed rows (*Weeks-long session*). If it fails, apply the fallback in design.md *Query count* and record the result in the design. Verify by running the tagged test with `mix test --only timescale_bench`.

## 6. Timeline and playback

- [x] 6.1 Add the `SecantServiceWeb.SystemView.Timeline` component with its colocated hook `.SystemTimeline` (Decision 8). The hook:
  - draws the track, gaps and cursor from `data-*` attributes;
  - handles pointer and keyboard input;
  - throttles `"scrub"` to 100 ms and sends `"scrub_end"`;
  - ignores server `data-at` updates while dragging;
  - formats the time in the browser locale.

  Put its pure parts in `assets/js/system_timeline.mjs` (imported as `@/js/system_timeline.mjs`), with `system_timeline.test.mjs`, and add that file to the `node --test` step in `.github/workflows/ci.yml`. Verify the node tests pass and that `mix assets.build` succeeds.
- [x] 6.2 Add playback to `NodeBrowserLive.System`:
  - speeds 1×/10×/60×/600×;
  - the target from `History.advance/3` on the monotonic clock, stopping at the end;
  - re-basing only on a scrub while playing;
  - `push_patch(replace: true)` on `"scrub_end"` and on stop, with a no-op `handle_params` for an unchanged time.

  Make the tick interval and the clock injectable for tests. Extend `system_history_live_test.exs` with *Playing at 60×*, *Playing into a gap* (including a step across two gaps, and several ticks after a gap with a slow reader, asserting that the cursor never moves backward), *Slow reads while playing*, *End of the session* and *Sharing a moment*. Build expected paths with `~p`, which encodes `host:port`. Verify the file passes.

- [x] 6.3 Make a historical view's plots follow the chosen time (Decision 8, *Plots*; spec *Plots follow the chosen time*). Set `sys.at` and push `"sv-cursor"` on each applied read; render `data-sv-cursor` around `sv_plot`'s plot. In the chart hook, add `assets/js/charts/cursor.mjs` (line series per time axis, `followWindow`, user zoom width, immediate detail fetch) with `cursor.test.mjs`, and add it to the `node --test` step in CI. Test in `system_history_live_test.exs` that the plot starts at the shown time and is told each new one, and in `system_view_live_test.exs` that a live plot has no cursor. Check in the browser: opening at a time, keyboard steps, a wheel zoom then a step, playback at 60×, and no cursor on live and data browser plots.

## 7. Integration

- [x] 7.1 Check in the browser against the user's running dev server. See the `run-app` skill; never start, stop or reload the server, and don't run `mix run` against the dev DB. The setup is a sim node declaring a power supply and a gas manifold, and a directory definition with views in `SECANT_SYSTEMS_DIR`. Walk through:
  - the Systems page;
  - the live view, with a valve toggle on both member-write paths, a setpoint typed while values update, and `stop`;
  - the dashboard header link;
  - the historical view: scrub, play at 60× across a gap, copy and reopen the URL;
  - editing the view's body and seeing the open pages follow;
  - the size of one value-update diff on the live view (Decision 3), noted in the PR.

  Done 2026-12-02 against the ROCK-IT sim nodes, with definitions for their `RockitGasDosing` and `MassFlowController` systems. The sim's valves are `enum {closed, open}`, so the planned bool valve became an enum one; its struct has no optional members, so only the whole-value member write ran against a real node, and the branch write is covered by tests. No session had a recording gap, so playback across a gap is covered by tests only. Findings, all fixed:
  - each value update re-sent the whole body (26 kB on the gas dosing view); now only what changed (185 B). See Decision 3;
  - shapes in an SVG state group showing a two-member enum were not coloured; they now get `data-on`;
  - the shown time above the timeline was bare ISO in UTC next to local-time labels; it now says UTC.

  Record what was checked in the PR description. Ask the user for a dev server restart if a change needs one.
- [x] 7.2 Run `mix precommit` and fix everything it reports, until it passes.
