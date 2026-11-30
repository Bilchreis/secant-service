# Tasks

Every test file of this change is `async: false`: loaded modules, the registry term and the compiler option are VM-wide. Each test unloads what it loaded in `on_exit` (task 1.1), and wraps loads that are expected to fail in `ExUnit.CaptureIO.with_io(:stderr, …)`, because the compiler prints its errors as well as returning them.

## 1. Building a directory

- [x] 1.1 Add a test helper `test/support/runtime_systems.ex` that writes definition sources into a directory: a system definition with one role (card and plot optional), with module names unique per call, plus helpers to write an arbitrary file and an `on_exit` cleanup that unloads everything a test loaded (`:code.purge/1`, `:code.delete/1`), erases the registry term and puts `:ignore_module_conflict` back. Verify `MIX_ENV=test mix compile --warnings-as-errors`.
- [x] 1.2 Add `SecantServiceWeb.Systems.Build` with `load(dir, report)` as in design.md Decision 3, steps 1 to 3 and 6, calling `report` with the names read from the syntax trees and with each compiled module:
  - scan `**/*.ex`; a directory that does not exist is an error, one without `.ex` files an empty build;
  - parse every file and collect all syntax errors; read the `defmodule` names following nesting;
  - refuse foreign names with the predicate of Decision 3 (`:code.where_is_file/1` on `"<module>.beam"`, or `:erlang.pre_loaded/0`) and names defined in two files;
  - compile with `:return_diagnostics` and `:each_module` (called with file, module, bytecode), with `Code.put_compiler_option(:ignore_module_conflict, true)` around it and the previous value put back;
  - find the system definitions by behaviour; return the build without deleting any module and without undoing anything on failure.

  Diagnostics from every source have one shape (severity, message, file, position). In `test/secant_service_web/systems/build_test.exs` (`@tag :tmp_dir`), verify:
  - files in subdirectories are loaded, `.exs` and other files are not;
  - a definition and a helper module in another file load together;
  - a second load of a changed file replaces the module;
  - a missing directory is an error and an empty one a build without definitions;
  - a syntax error reports file and line, and the errors of two broken files are reported together;
  - a file defining `SecantServiceWeb.Systems.Components` is refused before compiling, and the service's module still has its functions;
  - a file defining `:erlang` is refused;
  - the same module in two files is refused;
  - a call to a function that does not exist loads and returns a warning with file and line;
  - `report` received the syntax-tree names and every compiled module;
  - the compiler option has its previous value after a successful and after a failed load.
- [x] 1.3 Add the second foreign check and the contract check (Decision 3, steps 4 and 5) and `Build.rollback(active, names)` (Decision 4): restore changed modules of the active build from kept bytecode by MD5; put a foreign module back from its file with `:code.get_object_code/1` and `:code.load_binary/3`, never delete one; remove the other named modules. Verify in the same test file, each time with a load followed by a rollback:
  - two changed files, one that compiles and one that sleeps and then fails to compile: after the rollback neither change is in effect and both old modules answer as before;
  - with no active build, a failed load and rollback leave none of its modules loaded;
  - a module of the service that is already loaded, defined again under a computed name: the load fails, and after the rollback the service's module is loaded with its own functions and without the directory's;
  - rollback with the names reported up to the point where the compiling process was killed, after one file had compiled: that file's module is back to its old version, or removed if it was new;
  - each contract breach fails the load and names the definition: a role module that does not exist, a missing callback, `roles/1` raising for a listed version, `card/0` without `shown_parameters`, `plot/0` returning a map;
  - after any of these, a corrected directory loads.

## 2. The loader and the registry

- [x] 2.1 In `SecantServiceWeb.Systems`, add the registry of design.md Decision 7: `configured/0` returns the explicit `:systems` list unchanged, otherwise the directory's definitions by module name followed by `discovered/0`, minus `:disabled_systems`; add `generation/0`. Update the moduledoc and the comment in `config/config.exs`. In `test/secant_service_web/systems_test.exs`, verify the new scenarios of `specs/system-module-cards/spec.md`: a directory definition is found; an explicit list leaves an unlisted directory definition out; `:disabled_systems` switches a directory definition off; a directory definition wins over a built-in one for the same system, version and role; a role only the built-in one has still matches the built-in one. The existing tests pass unchanged.
- [x] 2.2 Add the load process (design.md Decisions 6 and 7), as a function the loader starts under `SecantService.TaskSupervisor`:
  - register under the fixed name, and if it is taken monitor the holder, wait for it to end and try again; read the active build and generation from the term; save `:ignore_module_conflict`;
  - run `Build.load/2` in a child and collect the reported names;
  - on `{:ok, build}` commit in the order of Decision 7: delete the modules the previous commit retired, store the term (build, generation + 1, newly retired modules), broadcast `{:system_definitions, generation}` on the new `Topics.system_definitions/0`;
  - on an error, a crash of the child, or the time limit `:systems_load_timeout_ms`: kill the child's whole process tree, repeating until no descendant is left, and call `Build.rollback/2`; store and broadcast nothing;
  - put the compiler option back in an `after` clause and return the result.

  Document the topic in `SecantService.Topics`. In `test/secant_service_web/systems/load_test.exs`, running the load process directly, verify:
  - a success raises the generation by one and broadcasts it; a failure broadcasts nothing and keeps generation, definitions and modules;
  - a module a load removes is still loaded after that load and gone after the next successful one;
  - a file that loops while compiling fails at the limit (set short for the test): the fixture registers its compiling process under a name, and the test monitors it and asserts the `:DOWN`; the compiler option is back; a following valid load succeeds;
  - one changed file that compiles and a second that loops: after the limit the first file's module is back to its old version;
  - a second load process started while one runs does not run a pipeline until the first has ended.
- [x] 2.3 Add `SecantServiceWeb.Systems.Loader` (design.md Decisions 5 and 6):
  - `init/1` only continues into the first load;
  - the scan every `:systems_poll_ms` with path, modification time and content hash, `:missing` for a directory that does not exist, the quiet-interval rule and the remembered failed fingerprint; no scan while a load runs;
  - `reload/0` as a call answered with the result of the load that covers it, without a timeout of its own;
  - one log entry per attempt (Decision 9); `status/0`, answering from the term with the last attempt unknown when the process is not running.

  In `test/secant_service_web/systems/loader_test.exs` (`start_supervised!`, `:systems_poll_ms` false, driving scans by sending the poll message and syncing with `:sys.get_state/1` and `reload/0`, no sleeps), verify:
  - the first load happens after `init/1` returns, and a broken or missing directory still gives a running loader with no definitions and a failed status;
  - a missing directory that appears later is loaded; a directory that disappears after a load keeps the definitions and fails; a directory that is deleted and then recreated empty is loaded as empty;
  - a changed fingerprint is loaded on the second scan that sees it, not the first; an edit that keeps size and modification time is seen;
  - a failed fingerprint is not compiled or logged again until the directory changes;
  - a poll message and a `reload/0` arriving during a load start no second load, one more load runs after it, and `reload/0` returns that load's result;
  - a loader killed with `:kill` during a slow load: the load still ends (commit for a valid directory, rollback for a broken one), and a loader started afterwards runs its first load only after that one has ended;
  - the log entries of a failed load (file, line, message) and of a load with a warning (`ExUnit.CaptureLog`);
  - `status/0` lists definitions, diagnostics, directory and time, and with the loader stopped the definitions and generation with the last attempt unknown.
- [x] 2.4 Read `SECANT_SYSTEMS_DIR` into `config :secant_service, :systems_dir` in `config/runtime.exs` (every environment but `test`; empty means unset). In `SecantService.Application`, start a supervisor holding the loader (`:one_for_one`, `max_restarts: 3`, `max_seconds: 5` written out; the loader `restart: :permanent`), itself with `restart: :temporary`, after `SecantService.TaskSupervisor` and before the endpoint, only when a directory is set. Verify with a test that the child is absent without the setting; that a loader killed four times in a row makes its supervisor exit while a root supervisor started for the test and a sibling child keep running; that `status/0` still answers then; and that `mix test` passes with the variable unset.
- [x] 2.5 Add a test on `SecantService.NodeCase`: with a node connected and recording, reload a directory twice (one success, one failure) and assert the node's services are the same processes and readings sent across the reloads are all stored.
- [x] 2.6 Add `test/secant_service_web/live/runtime_system_card_test.exs`: with a fixture node binding `PowerSupply:0` (`put_systems/2`) and no `:systems` list configured, load a directory with a `PowerSupply` definition through a started loader and assert the dashboard renders `#card-<name>[data-system="PowerSupply:0"]` with the directory's body; then remove the file, reload, and assert a fresh dashboard shows the generic card.

## 3. Open pages follow

- [x] 3.1 In `DashboardLive` and `NodeBrowserLive`, when connected subscribe to `Topics.system_definitions/0` and only then read `Systems.generation/0`; remember it. On `{:system_definitions, generation}` with a newer generation and a node with bindings, `push_navigate(to: path, replace: true)` to the page's own URL built from the shown node and selected module (design.md Decision 8). Ignore older generations and nodes without bindings. In the test file of 2.6, verify with `assert_redirect/2`:
  - a dashboard on a bound node with a module selected navigates to its own path including `node` and `module`, and the fresh mount shows the changed body;
  - a dashboard on a node without systems does not navigate;
  - a failed load does not navigate and the page still shows the custom card;
  - a message with the generation the page mounted with does not navigate;
  - the node browser on a recorded node with systems navigates to its own path with `module`.

## 4. Check command, image and documentation

- [x] 4.1 Add `SecantService.Release.check_systems/1` and `rel/overlays/bin/check_systems` (design.md Decision 10): call `Application.load/1`, load the directory with no active build, print the definitions or the diagnostics, halt with 0 or 1; the script supplies a placeholder for each of the three variables `runtime.exs` requires that is unset. Unit-test the function's result (not the halt) on a valid and a broken directory. Verify by hand that `MIX_ENV=prod mix release` followed by `bin/check_systems <dir>` exits 0 on a valid directory and 1 on a broken one, with no database running.
- [x] 4.2 Add a sample directory `test/fixtures/systems_sample/` (one system definition with a card body using `Systems.Components` and a lines plot). In `.github/workflows/docker-build-push.yml`, run `check_systems` on it inside the built image, on every build and before the push, and fail the job on a non-zero status. Verify the step runs green in the pull request and fails when the sample is broken on purpose (try locally with `docker run`).
- [x] 4.3 Document in `README.md` (a section "System definitions from a directory") and in the moduledocs of `SystemDefinition`, `Systems` and `Systems.Loader`:
  - the setting, the directory layout, and that `.ex` files only are read;
  - Docker: the commented volume and variable in `docker-compose.yml` and `.env.example`, mounted read-only and readable by `nobody`;
  - how a change is picked up, that a deployment should replace the directory in one step, what a failed load does, and where to look (the log, `Loader.status/0` through `rpc`);
  - what code in the directory may rely on: the two behaviours, `Systems.Components`, the plot structs, the body's assigns, the existing hooks through those components, and the styling rule (helper components, classes the application uses, inline styles, theme variables);
  - what is not supported: routes, scripts, stylesheets, tables and processes, colocated hooks and JS, implementations of consolidated protocols; and the trust model of design.md Decision 11;
  - that open pages re-mount after a load and may reconnect during one;
  - the check command for a definitions repository's CI;
  - the dev-mode note on reloading after application code changes.

  Verify the documented `docker run … check_systems` command works as written against a locally built image.

## 5. Integration

- [x] 5.1 Load the `use-sobelow` skill and run `mix sobelow --skip --exit low`. If runtime compilation is flagged, add the skip with the reason of design.md Decision 11. Verify the command exits 0.
- [x] 5.2 Run `mix precommit` and fix what it reports.

## Workflow follow-up

- Archive `add-system-module-cards` before this change: its `system-module-cards` spec is the target of this change's MODIFIED requirements, and `openspec/specs/` does not hold it yet.
