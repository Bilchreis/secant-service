# Tasks

Tests run with their own `MIX_TEST_PARTITION` if several run at once. Nothing here starts the app against the development database.

## 1. Finalise without losing samples, as Oban jobs

- [x] 1.1 Turn `Finaliser` into an Oban worker as in design.md, with the queue, the cron entry and the pruner in `config.exs`, and remove its process and its configuration; verify with a test that the crontab passed to Oban holds the sweep next to a trigger of `SecNode`
- [x] 1.2 Store every channel before the cycle is done, and delete only chunks that are covered; verify with tests that a refused channel leaves the cycle unfinished with all chunks, that the next job finishes it as complete, that a late part adds to a stored channel and changes none of its samples, also if it starts at 0 with other values, that all channels have one stride then, and that a chunk stored during the join is not deleted
- [x] 1.3 Check in the sweep and in each job whose turn it is; verify each row of the table in design.md with a test, for a job that was created before, and that a cycle taken up during the join is not marked as done
- [x] 1.4 Hand cycles over in a task from `Incremental` (at its start after it is ready) and `NodeManager`, also a row without an acquisition and chunks; verify with tests that two handovers create one job, that such a row gets done and the next acquisition opens a cycle, and that it is not taken for empty when its chunks can't be read

## 2. Adapt what used the process

- [x] 2.1 Adapt the tests of the recorders, services and `NodeManager` to jobs, let the tests wait for handovers in flight before they give the database back, and update the moduledocs that describe the finaliser; verify that the tests of these files pass five times in a row
- [x] 2.2 Run `mix precommit` and verify that it passes
