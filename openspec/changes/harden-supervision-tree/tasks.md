# Tasks

Tests run with `mix test`, with their own `MIX_TEST_PARTITION` if several run at once (each run opens about 44 database connections, and the server allows 100). Nothing here starts the app against the development database.

## 1. Keep web failures away from the application

- [x] 1.1 Start `SystemNav.Cache` and `DistributedSystems` with a `BackoffSupervisor` each in `application.ex`, with `:min_pause` from `:node_retry_interval`, and say why in the comments; verify with a test for each that after four kills (one more than the limit) the application supervisor is the same process and the helper runs again. The test restarts the child of the application supervisor at its end, so that no pause is left for the next test. `application_test.exs` and the tests using `NodeCase.restart_distributed_systems/1` pass
- [x] 1.2 Verify with a test that a page with system tabs opens while either helper is down

## 2. Renew lost subscriptions (after group 1)

- [x] 2.1 Add `ClientSubscription.lost?/1`, replace the monitor by `subscribed?`, and handle `{:EXIT, _, _}` in both helpers as in design.md, decision 2; let the Cache read a node again that it could not read while its services run; correct the comments about the monitor; verify with a test for each helper that after killing its partition of `SecantService.PubSub`, and separately of the client's PubSub, it has each subscription exactly once and a node that connects afterwards shows up, and that the Cache shows a node whose first read failed. The test process must not be subscribed to a PubSub while its partition is killed: with few CPU cores there is only one, and it would die with it
- [x] 2.2 Verify that a killed client PubSub leaves both helpers the same processes with each subscription exactly once; stop the `NodeManager` of the test before, as it can't start while the PubSub is down. The existing tests for a restart still pass; the one in `distributed_systems_test.exs` reads `subscribed?` instead of `pubsub_ref`

## 3. Keep live plots away from recording

- [x] 3.1 Start `PlotCache` with a `BackoffSupervisor` in `NodeServices` as in design.md, decision 3, and update the moduledocs of `NodeServices` and `PlotCache`; verify with a test that four kills leave `NodeDBWriter` and `RecordingTracker` the same processes and the span open, that values sent meanwhile are stored, and that the cache publishes again

## 4. Survive impossible timestamps

- [x] 4.1 Add the guard `is_node_time/1` to `SecantService.Util`; verify its limits (both ends, 1e308, a huge integer, a non-number) with a test
- [x] 4.2 Use it in `Reading.Storage.to_datetime/1` and `AcquisitionRecorder.Common.from_seconds/1`; verify with tests that 1e308 gives the current time, and with a fake node that its other parameters are stored by the same writer process, also when its services start while 1e308 is the current value
- [x] 4.3 Use it in `ValueFreshness`, `PlotDB.Builders`, `Sparkline`, `HistoryDB` and `XYPlot.Points`, and search for further conversions of a report's `t`; verify with a dashboard test that the page with a plot and the value opens and survives a live value with 1e308, and with a unit test for `Sparkline` and for `XYPlot.Points`

## 5. Start new sessions without old values

- [x] 5.1 In a worktree of `secant-client`, from `origin/main`: clear all data reports when the handshake finds a changed description, and keep `prune/2` for a `describe` on a live connection; verify in `node_statem_test.exs` that no old value is left when `activate` is sent, that values sent after `activate` are kept, that an unchanged description keeps all values, and that the live `describe` still only drops removed parameters
- [x] 5.2 Open a PR there and release it (became part of 0.7.0); the user approves the package on hex.pm
- [x] 5.3 Update `secant_client` in `mix.exs` and `mix.lock`; extend the changed-description test in `test/e2e/node_reconnect_test.exs`; wait until the node has values before it is restarted, and for stored readings of the new session after it; take the time of the restart after the old server has stopped; verify that there are some and that none is older than the restart. Frappy sends new timestamps after a start, so here the timestamp tells. The returning node sends its values a second late: otherwise they mostly replace old ones before the recording starts, and the test misses them

## 6. Check the whole

- [x] 6.1 Run the new tests and those of the files they are in five times, and verify that none fails now and then
- [x] 6.2 Run `mix precommit` and verify that it passes
