# Tasks

## 1. Measure the get_data reply time

- [x] 1.1 On a machine with the nodebook potentiostat sim, fill the channel buffers to 100 000 and then 1 000 000 points (`max_points`). Time `do <channel>:get_data` from sending it to the end of the reply line with a plain TCP client (no secant-service), three runs each, and note the reply size. Write the results into design.md under "Measurements", with the verdict:
  - under about 2.5 s at 1 000 000 points: no client change;
  - otherwise: a follow-up change in secant_client for a per-request timeout.

  This change goes ahead either way. Verify that design.md holds the numbers and the verdict.

## 2. Detection

- [x] 2.1 Load the `ash-framework` skill. Add `Acquisition.recordable_channels/2` (design.md Decision 2):
  - AcquisitionChannel interface class;
  - `get_data` with no argument, or `_get_data` (`get_data` wins), with the name kept as `command`;
  - result `matrix`, or `array` of `double`/`int`;
  - the kind, the result datainfo and the unit (array members' unit, or the matrix channel's `value` unit).

  Extend `test/secant_service/acquisition_test.exs` with the spec scenarios: nodebook potentiostat, frappy's custom command name, both names, matrix channel, channel without usable get_data, missing module, and `get_data` with an argument. Base the nodebook case on the sim_potentiostat description (`_get_data`, roles `t`, `potential`, `current`, `cycle`, `sequence`, `temperature`). Verify the file passes.

## 3. Decoding and normalising

- [x] 3.1 Add `SecantService.AcquisitionData.Decode` (design.md Decision 5). It covers:
  - matrix validation and blob decoding (moved from `NodeControl.validate_matrix/2`, which now delegates to it);
  - array packing to `"<f8"`/`"<i8"`;
  - the `truncated` check;
  - the 1-D thinned copy (stride `ceil(n / 20_000)`, `"<f8"`);
  - decoding a stored blob back to numbers for every SECoP elementtype.

  Add `test/secant_service/acquisition_data/decode_test.exs`:
  - the spec's matrix example (`[2, 3]`, `"<f4"`, values 1–6);
  - array of double and array of int;
  - a non-numeric member, a wrong blob size, a wrong dimension count, and an int out of int64;
  - truncated at `maxlen`, and not truncated below a larger declared `maxlen`;
  - thinning 1 000 000 → 20 000 points at stride 50, and 5 000 → 5 000 points.

  Verify this file and `node_control_test.exs` pass.

## 4. Storage

- [x] 4.1 Add the resources `SecNodes.AcquisitionCycle` and `SecNodes.AcquisitionChannelData` (design.md Decision 6):
  - attributes, identities and indexes, including the partial unique index on open cycles;
  - `:record` upsert (never changes a `:done` row), `:store` upsert on `[cycle_id, role]`;
  - reads `:for_session` (keyset pagination, newest first) and `:unfinished_for_session`;
  - `data` and `thin` with `select_by_default? false`;
  - `on_delete: :delete` references;
  - the `STORAGE EXTERNAL` `custom_statements`;
  - code interfaces on the `SecNodes` domain.

  Run `mix ash.codegen record_acquisition_data` (no DB access). Check that the generated migration touches no existing table and includes the storage statement.
- [x] 4.2 Add `sum(:acquisition_cycles, :data_bytes)` to `SecNode.disk_size_bytes`. Add `test/secant_service/sec_nodes/acquisition_cycle_test.exs` (test DB only):
  - a `:done` cycle is not changed by a late upsert;
  - a second open cycle for the same controller is refused;
  - a channel row's `data` is not selected by default;
  - `:store` twice gives one row;
  - destroying the session deletes its cycles and channel rows;
  - `disk_size_bytes` includes `data_bytes`.

  Verify the file passes.

## 5. Recorder

- [x] 5.1 Add `SecantService.AcquisitionRecorder` as the last child of `NodeServices`. `init/1` returns `:ignore` without recordable channels. Add:
  - the status classification and cycle state machine (design.md Decision 3);
  - status times from the `t` qualifier;
  - writes through one linked task at a time;
  - broadcasts on a new `Topics.acquisition_cycles(uuid)`.

  Update the `NodeServices` and `RecordingTracker` moduledocs. Add `test/secant_service/acquisition_recorder_test.exs` with an injected writer:
  - IDLE→BUSY opens a cycle at `t`;
  - PREPARING→PREPARED opens nothing;
  - BUSY→PREPARED→BUSY→IDLE is one cycle;
  - PREPARED→IDLE after stop ends it;
  - BUSY→ERROR records the end status;
  - a repeated status is ignored.

  Verify the file passes.
- [x] 5.2 Add fetching (design.md Decision 4):
  - one linked task per controller, channels in sequence;
  - `get_data` through the injectable `:acquisition_get_data` (default: `NodeStatem.execute_command/4`, the client's 5 s timeout);
  - fetch only while recording is possible;
  - two retries;
  - the `[:secant_service, :acquisition_recorder, :fetch]` telemetry event (`duration`, `bytes`; `equipment_id`, `channel`, `result`);
  - the supersede guard;
  - storing channel rows, then finishing the cycle with `complete`, `truncated`, `sample_count` (aligned 1-D equal lengths) and `data_bytes`;
  - database retries via `DBErrors.transient?/1`.

  Extend the recorder test:
  - one fetch per channel at the cycle end and none while BUSY;
  - a failing channel leaves the cycle incomplete with the others stored;
  - `{:error, :timeout}` on every attempt leaves the channel missing, the cycle incomplete, a warning naming the timeout, and a telemetry event with `result: :timeout`;
  - a BUSY status arriving before the fetch result discards it;
  - unequal lengths give no `sample_count`;
  - a full buffer sets truncated.

  Verify the file passes.
- [x] 5.3 Add restart and reconnect reconciliation (design.md Decision 7), from unfinished cycles and `NodeValues.get_snapshot/1`. It runs at start and whenever recording becomes possible again. Extend the recorder test:
  - an open cycle with the controller IDLE is closed at the resent status time and fetched with `catch_up`;
  - a pending cycle with the controller BUSY is finished as incomplete with no channels;
  - an open cycle with the controller BUSY stays open;
  - nothing is fetched while the node is inactive.

  Verify the file passes.
- [x] 5.4 Check that the recorder doesn't disturb existing services. A recorder crash in a test restarts only the recorder: the `RecordingTracker` pid and its open span are unchanged, and `NodeDBWriter` keeps writing. Verify `recording_tracker_test.exs`, `node_db_writer_test.exs` and the new tests pass.

## 6. Aligned rows

- [x] 6.1 Add `SecantService.AcquisitionData.aligned_rows/3` (design.md Decision 8):
  - thinned by default, `full: true` for the full data;
  - `t_us` = cycle start + t × 10⁶;
  - errors `:not_aligned` and `:no_time_channel`.

  Document the row shape as matching `PlotDB.XY.aligned/2`. Add tests: the spec's "Rows from a cycle" example, the not-aligned and no-t errors, and that the thinned and full reads agree at the thinned indices. Verify they pass.

## 7. Session page cycles list

- [x] 7.1 Load the `daisyui` skill. Add the "Acquisitions" section to `NodeBrowserLive.Index` (design.md Decision 9):
  - shown only when the session has cycles;
  - streamed, 50 per page with keyset pagination, newest first;
  - columns controller, start, end/running, duration, end status, samples, channel roles, size;
  - markers for pending, truncated (with a tooltip), incomplete (missing roles) and catch-up;
  - live updates from `Topics.acquisition_cycles(uuid)`;
  - DOM ids `acquisition-cycles` and `cycle-<id>`.

  Add LiveView tests:
  - a session with three cycles lists them newest first;
  - a session without cycles has no `#acquisition-cycles`;
  - running, truncated and incomplete markers are shown;
  - a broadcast updates a pending row in place.

  Verify they pass.

## 8. Integration

- [x] 8.1 Optional manual check against a nodebook potentiostat sim (see the ROCK-IT sim nodes notes), with the dev server the user runs: run one cycle with hold/continue, then check that one cycle appears with aligned `t`/`u`/`i` channels and the expected sample count. Check that the fetch telemetry durations match the task 1.1 measurements.
  Done in the last council round of #249: the end-of-cycle fetch ran against a live nodebook sim and every stored channel matched the node's `_get_data` byte for byte.
- [x] 8.2 Run `mix precommit` and fix every issue it reports. Verify it ends clean.

## Workflow follow-up

- nodebook (separate repo): declare each channel's `max_points` as the `maxlen` of its `get_data` result instead of `MAX_POINTS`, so secant-service can mark nodebook cycles truncated.
