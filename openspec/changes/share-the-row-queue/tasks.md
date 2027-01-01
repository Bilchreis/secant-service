# Tasks

## 1. The queue

- [x] 1.1 Add `SecantService.RowQueue` as in design.md; verify with tests of the module that rows are written in order and one at a time, that a newer version replaces a waiting one also while the older is being written or is refused, that it pauses after an error that may pass and after an exit, that a raised exception is a refusal, and that a drain repeats until its deadline, returns what was written and refused, and keeps the rest

## 2. Its users

Their tests look into the state of the process to see what waits. These helpers change, what the tests check does not.

- [x] 2.1 Use it in `EndOfCycle`; verify with its tests, and new ones that a stop repeats a write that fails once, and that a stop during an outage still waits for a fetch that is storing a cycle and then writes what waited before
- [x] 2.2 Use it in `Incremental`; verify with its tests, and a new one that a cycle that has ended, and whose row still waits, is written and handed over on a stop
- [x] 2.3 Use it in `RecordingTracker`; verify with its tests, including those for two open spans, and a new one that a refused open row does not undo the closed one that replaced it
- [x] 2.4 Run `mix precommit` and verify that it passes
