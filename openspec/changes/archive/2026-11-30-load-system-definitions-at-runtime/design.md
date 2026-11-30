# Design

## Context

See proposal.md (Why). The relevant state of the code on `main`:

**Finding definitions.** `SecantServiceWeb.Systems.configured/0` returns `config :secant_service, :systems` if it is a list, otherwise `discovered/0`: the modules of the `:secant_service` application under `SecantServiceWeb.Systems.` that declare the `SecantServiceWeb.SystemDefinition` behaviour. `:disabled_systems` is subtracted. All of it is read at call time. `matches/2` tries the definitions in that order; the first with a role module for the binding's role, whose required parameters the module has, wins.

**Who calls it.**
- `DashboardLive.assign_systems/1` computes `%{uuid, bindings, matches, shown}` once per description, keyed by the session uuid, and skips the work when the uuid is unchanged.
- `NodeBrowserLive` computes `%{bindings, matches}` in `mount/3`.
- `ModuleGrid` calls `Systems.card/1` (the role's `card/0`) on every render and calls the body it returns. The body is never stored in a LiveView's state.
- `ModuleDetail` calls `Systems.plot/1` on every render, but `HistoryDB` reads `plot_spec` only when the component is first initialised.

**Page state.** Both pages keep the node and the selected module in the URL (`/dashboard?node=…&module=…`, `/browse/node/:uuid?module=…`). The dashboard already re-mounts itself with `push_navigate` when the user switches nodes. The plotted parameter is not in the URL.

**Access.** The dashboard and the data browser have no login; anyone who can reach the service can write parameters. There is no admin role.

**Supervision.** `SecantService.Supervisor` is `:one_for_one` with the default intensity (3 restarts in 5 seconds). A child that crash-loops restarts the whole application, node connections included.

**Deployment.** A Mix release in a Debian image, run as user `nobody`, configured through environment variables in `config/runtime.exs`. `runtime.exs` raises in `prod` without `DATABASE_URL`, `SECRET_KEY_BASE` and `TOKEN_SIGNING_SECRET`. Release helpers live in `SecantService.Release` (which calls `Application.load/1` itself) and `rel/overlays/bin/`.

**What was tried** (throwaway release built from `main`, Elixir 1.20.1, driven through `bin/secant_service eval`; nothing of it is in the repository):

| Question | Result |
|---|---|
| Can the release compile HEEx from source? | Yes: a function component using `<.icon>`, a LiveComponent and a LiveView with `use SecantServiceWeb, …` and a `~p` route compiled. Rendering the function component gave the right HTML. The LiveView and LiveComponent were not mounted. |
| Does a second compile replace the first? | Yes, in the same VM. |
| Two files, one fails to compile | `Kernel.ParallelCompiler.compile/2` returns `{:error, …}` with file and position. **A module that compiled is live as soon as it compiles and stays live after the failure**: with a slow failing second file, the first file's new version answered during the compile and afterwards. So rollback is required (Decision 4). |
| Restore from kept bytecode | `:code.load_binary/3` with the binaries the `:each_module` callback had delivered brought the modules back. The MD5 of loaded code equals `:beam_lib.md5/1` of the kept binary. |
| A file defines `SecantService.Topics` | Compiled without a warning and replaced the service's module. So this must be refused (Decision 3). Afterwards `:code.load_file/1` returned `{:error, :not_purged}`; `:code.get_object_code/1` with `:code.load_binary/3` brought the service's module back (Decision 4). |
| Does `:code.where_is_file/1` tell the service's modules apart? | Yes: given `"Elixir.SecantService.Topics.beam"` it finds the file, likewise for `Phoenix.Component`, `String` and `:lists`. It returns `:non_existing` for a module compiled in memory. The VM's preloaded modules (`:erlang` and a few others) have no file and need `:erlang.pre_loaded/0`. |
| Call to a function that does not exist | Compiles; reported as a warning with file and position. |
| A file that loops while compiling, task killed after a timeout | The compiler's worker process kept spinning. Killing every process descended from the task stopped it, and a compile afterwards worked. `:ignore_module_conflict` stayed set after the kill (Decision 6). |

## Goals / Non-Goals

**Goals:**
- Definitions written for the directory use the same behaviours, helper components and plot structs as built-in ones; moving a definition between the two is a change of location only.
- A broken directory can never take the service down or stop recording, and never leaves it with half of a change once a load has ended.
- No new dependency and no change to the release build.

**Non-Goals:**
- Protection against a hostile directory. Code there runs with the service's privileges; the checks guard against mistakes.
- An atomic switch. While a load runs, modules go live one by one (see Decision 4 and Risks).
- Keeping an open page's transient state (zoom, the plotted parameter, a half-typed setpoint) across a reload.
- Isolating the dashboard from a card body that raises while rendering (see Risks).

## Decisions

### 1. Compile source in the running service

The service compiles the `.ex` files itself with `Kernel.ParallelCompiler.compile/2`.

- Definitions are always built against the exact Elixir, OTP, LiveView and application code that will run them. `~H` expands to LiveView internals at compile time, so this matters.
- The directory needs no build step and no Mix project.

Alternatives:
- **Precompiled `.beam` files**, as RabbitMQ and EMQX plugins: rejected. The plugin would have to be rebuilt for every service release, against matching versions of everything `~H` expands to.
- **Compile in a second VM and load the result with `:code.atomic_load/1`:** the only way to an atomic switch, but it needs a second node with the release's code paths and a way to ship binaries across. Not worth it for a window of a second or two that rollback closes.
- **Ship a definitions package as a Mix dependency of a custom image:** works today without this change, and stays possible. It does not avoid the rebuild and restart.

### 2. What the directory is

`SECANT_SYSTEMS_DIR` (read in `config/runtime.exs` into `config :secant_service, :systems_dir`, in every environment but `test`) names one directory.

- Every `**/*.ex` below it is compiled. Nothing else is read. Point it at a directory that holds only definition sources, e.g. the `lib/` of a repository.
- Modules may use any namespace that the service does not use. A system definition is a compiled module declaring the `SecantServiceWeb.SystemDefinition` behaviour, the same test `discovered/0` applies.
- One directory, not a list: subdirectories already separate sets of definitions.
- A directory that does not exist is a failed load (it keeps what was loaded before). A directory that exists and holds no `.ex` file is a successful load of nothing.

### 3. A load is a pipeline that ends in a build or in rollback

`SecantServiceWeb.Systems.Build` is stateless and has two functions.

`Build.load(dir, report)` runs the pipeline below and returns `{:ok, build}` or `{:error, diagnostics}`. `report` is a function it calls with the module names of the attempt as they become known. It does not undo anything itself.

`Build.rollback(active, names)` makes the VM's code match the active build again (Decision 4). Whoever runs a load calls it whenever the load did not end in `{:ok, build}`.

1. **Scan.** The sorted file list.
2. **Parse and name check**, before anything is compiled. Each file is parsed with `Code.string_to_quoted/2`; syntax errors of all files are collected. The `defmodule` names are read from the syntax trees, following nesting, and reported. The load stops here when:
   - a file does not parse;
   - a name is *foreign*;
   - two files define the same module.
3. **Compile** with `Kernel.ParallelCompiler.compile(files, return_diagnostics: true, each_module: …)`. The callback is called with `(file, module, bytecode)`, in the process that called `compile/2`, and reports the module. The compiler option `:ignore_module_conflict` is set with `Code.put_compiler_option/2` for the duration and put back afterwards, since replacing the directory's own modules is the point. It is a VM-wide option, not an argument of `compile/2`.
4. **Foreign check again**, with the same predicate, on the names the compiler produced. This catches names the syntax tree does not show (computed names, `defimpl`). If one is foreign the load fails; rollback puts the service's module back. Then **stale calls**: a module the build calls or captures (`&M.f/1`), read from each module's abstract code together with its import table (the import table misses captures, the abstract code misses `apply/3` with a literal module; the compile sets `debug_info` so the abstract code is there), that the build does not define, that is not foreign and that is still loaded comes from an earlier build. The compiler sees it loaded and does not warn, and it would be removed a generation later, so the load fails. The same rule makes the contract check accept a role module only if this build compiles it or it is foreign.
5. **Contract check.** For each system definition: `system/0` is a non-empty string, `versions/0` a list of non-negative integers, `roles/1` a map of strings to modules for every listed version. For each role module: it exports the three callbacks, `required_parameters/0` is a list of strings, `card/0` is nil or a map with a 1-arity `body` and a list of strings, `plot/0` is nil, a `LinesPlot` or an `ArrayPlot`. A raise, throw or exit in any of them fails the load.
6. **Build.** `%{modules: %{module => {file, bytecode}}, definitions: [module], warnings: […]}`. `Build.load/2` deletes nothing; modules the new build no longer defines are retired after the registry has switched (Decision 7).

**Foreign** is one predicate, used in steps 2 and 4 and in rollback: `:code.where_is_file(String.to_charlist(Atom.to_string(module) <> ".beam")) != :non_existing or module in :erlang.pre_loaded()`. It is true of every module of the release and of none compiled from the directory, and does not depend on which modules happen to be loaded.

The name check is for accidents: the realistic one is copying a module of the service as a starting point and not renaming it. Step 2 stops that before anything is replaced. Step 4 only fires for computed names, and in that case the service's module was replaced while the load ran.

### 4. Rollback restores from kept bytecode

The compiler makes each module live as soon as it has compiled, and leaves it live when a later file fails. So a load that does not succeed has to be undone. The active build keeps the bytecode of every module it loaded, and `Build.rollback(active, names)` makes the VM match it again:

- **Modules of the active build:** each one whose loaded code differs from the kept bytecode (compared by MD5) is loaded again from the kept bytecode with `:code.load_binary/3`.
- **Names of the attempt that are foreign:** each one whose loaded code is not the file's is put back from the file, with `:code.get_object_code/1` and `:code.load_binary/3`. Not `:code.load_file/1`: that returns `{:error, :not_purged}` here, because the service's original is still present as old code (tried in the release). A foreign module is never deleted.
- **All other names of the attempt** (new modules that are not part of the active build) are removed if loaded (`:code.purge/1`, `:code.delete/1`).

The names come from `report`, so they are known to the process that runs the load even when the compiling process had to be killed (Decision 6).

A module that the last commit retired is not part of the active build. If a failed attempt defined it again, the third rule removes it, one generation early. That is within what the spec asks.

Memory: the bytecode of a few dozen small modules, well under a megabyte.

Two consequences, both listed under Risks:
- While a load runs, new versions of some modules are already in use. A failed load ends with the old ones back.
- Loading a module again purges its previous old version, and a process executing that version at that instant is killed.

### 5. Watching by polling, with a quiet interval

The loader scans the directory every 2 seconds and builds a fingerprint from each file's relative path, modification time and a hash of its content. A directory that does not exist has the fingerprint `:missing`, which differs from that of an empty one.

- A load starts when the fingerprint differs from the one last attempted **and** equals the one of the previous scan. A copy or `git pull` in progress is therefore not compiled halfway, unless it pauses for longer than a scan. The documentation recommends replacing the directory in one step (rename, or a checkout elsewhere followed by a swap).
- The content hash catches an edit that keeps size and modification time; the modification time keeps `touch` working as a way to force a load.
- A failed attempt's fingerprint is remembered, so a broken directory is compiled and logged once, not every 2 seconds.
- No scan runs while a load is in flight. The first scan after it sees any change made meanwhile.
- A settled change is detected by the second scan after it, so within 4 s, inside the 5 s the spec asks for. The same holds after a running load has ended.
- `Loader.reload/0` loads regardless of the fingerprint. It is a call that is answered when the load covering it has ended, with that load's result (`{:ok, generation}` or `{:error, diagnostics}`); a call arriving during a load is covered by one more load after it. The call has no timeout of its own, since a load is bounded by the time limit. It is for `bin/secant_service rpc` and tests, and exits like any call when the loader is not running.

Two application settings, for tests: `:systems_poll_ms` (2000; `false` turns scanning off so that a test drives the loader directly) and `:systems_load_timeout_ms` (60 000). Neither is an environment variable.

Alternative: inotify through `:file_system`. Rejected: it is a dev-only dependency today, needs `inotify-tools` in the image, and does not see changes on some bind mounts and network file systems.

### 6. The loader schedules; a load process does the whole load

**The loader** (`SecantServiceWeb.Systems.Loader`) is a GenServer with `restart: :permanent`. It runs under a small supervisor of its own (`:one_for_one`, `max_restarts: 3`, `max_seconds: 5`, stated explicitly), which the root supervisor starts with `restart: :temporary`, **after `SecantService.TaskSupervisor`** and before the endpoint, and only when a directory is configured.

The loader only decides when to load. It scans (Decision 5), starts load processes, keeps the last result and answers `reload/0` and `status/0`.

- `init/1` returns `{:ok, state, {:continue, :load}}`. The first load therefore cannot fail or delay the start.
- It starts a load with `Task.Supervisor.async_nolink(SecantService.TaskSupervisor, …)` and handles the reply or the `:DOWN`; a load process that dies becomes a diagnostic.
- `Loader.status/0` returns the directory, the generation, the definitions and the last attempt's time, outcome and diagnostics. When the process is not running it answers from the persistent term, with the last attempt reported as unknown.

**A load process** carries one load from start to finish and does not depend on the loader staying alive:

1. It registers under a fixed name. **One load at a time:** if the name is taken (by a load that a loader started before it died), the load process monitors the holder, waits for it to end and tries again. Registration is atomic, so two pipelines never run at once.
2. It reads the active build and the generation from the persistent term (Decision 7), and saves the value of `:ignore_module_conflict`.
3. It runs `Build.load/2` in a child process and collects the names the child reports.
4. It ends the load one way or the other:
   - the child returned `{:ok, build}`: commit (Decision 7);
   - the child returned an error, crashed, or did not finish within the **time limit** (`:systems_load_timeout_ms`): kill the child and every process descended from it (found through `Process.info(pid, :parent)`), then `Build.rollback/2` with the collected names. Killing the child alone leaves the compiler's workers running, and the kill is repeated until no descendant is left, so that a worker spawned meanwhile cannot load a module after the rollback.
5. It puts `:ignore_module_conflict` back to the saved value and replies with the result. Steps 3 and 4 run inside `try … after`, so the option is put back even if a commit or rollback raises.

Because commit, rollback, the time limit and the compiler option all belong to the load process, the loader needs no cleanup of its own: it does not trap exits, and a loader that is stopped, crashes or is killed during a load leaves a load that still ends in a commit or a rollback. The restarted loader's first load waits for it (step 1) and then runs, since the new loader does not know the directory's fingerprint.

If the loader crash-loops, its supervisor gives up and is not started again. The application and its node connections are not restarted, and the definitions loaded so far stay in use. In that state the directory is no longer watched, `Loader.status/0` still answers, `Loader.reload/0` exits, and the supervisor's exit is in the log. Recovery is a restart of the service.

A load process is only ever killed from outside when the application stops.

### 7. The registry: one persistent term that also holds the active build

One `:persistent_term` key holds `%{generation, definitions, modules, retired}`: the active build with its bytecode, and the modules waiting to be deleted.

A successful load is committed by its load process in this order:

1. delete the modules retired by the *previous* commit, except those the new build defines again;
2. store the term with the new build, `generation + 1`, and `retired` set to the modules the old build had and the new one has not;
3. broadcast.

So a module that a load removes stays loaded for one more generation. Between steps 2 and 3, and until an open page has re-mounted, pages still call modules of the old build; deleting them at once would crash those pages.

`SecantServiceWeb.Systems.configured/0` becomes:

- `config :secant_service, :systems` if it is a list (unchanged: exactly that list);
- otherwise the directory's definitions by module name, then `discovered/0`;
- minus `:disabled_systems`.

`Systems.generation/0` returns the stored generation, 0 when nothing was loaded. The generation only increases, also across a loader restart, because it lives in the term.

- Directory definitions first, so a deployment can replace a shipped definition for a system. Per role the existing first-match rule applies: a role the directory's definition does not cover still falls through to the built-in one.
- A persistent term because the read is on the mount path of every page and the write is rare. Replacing the term makes the VM scan all process heaps once; with a few thousand processes that is milliseconds, on an event an operator triggers.

Alternative: keep the state in the loader process and ask it. Rejected: every dashboard mount would queue behind it, and the state would be lost with the process.

### 8. Open pages re-mount

Topic `Topics.system_definitions/0` on `SecantService.PubSub`; message `{:system_definitions, generation}`, sent after a successful load only.

`DashboardLive` and `NodeBrowserLive`:

- subscribe first (when connected) and read `Systems.generation/0` after that, both before working out the node's matches, so that a commit in between cannot be missed (at worst it causes one extra re-mount); remember that generation;
- on a message with a newer generation, when the shown node has at least one binding, `push_navigate(socket, to: path, replace: true)` to the page's own URL built from the shown node and selected module (`/dashboard?node=…&module=…`, `/browse/node/:uuid?module=…`), so a page opened without query parameters keeps them too. That mounts a fresh LiveView in place and adds no browser history entry.
- ignore everything when the node has no bindings: no definition can affect it.

`DashboardLive.assign_systems/1` needs no change: the fresh mount computes everything new.

Alternative: refresh in place by recomputing `systems`. Rejected for now, because it is easy to get subtly wrong:

- matches are equal when only code changed, so LiveView's change tracking would skip the cards; a generation would have to be threaded through `ModuleGrid` into each body, and `__changed__` cleared for it;
- `HistoryDB` reads the plot spec once per component id, so a changed plot would need a new id.

A re-mount avoids both. Its cost is a plot reload and the loss of transient input on pages that show a node with systems, on an event that is rare outside development, where the re-mount is the feedback the author wants.

### 9. Reporting: the log

- One entry per attempt, written by the load process: `info` on success (generation, number of definitions), `warning` on a success with compiler warnings (each warning), `error` on failure with its diagnostics, capped at 20. The loader adds an entry only for a load process that crashed.
- **Diagnostics** have one shape whatever their source (parser, name check, compiler, contract check, time limit): severity, message, file and position where known.
- `Loader.status/0` gives the same on request: `bin/secant_service rpc 'IO.inspect(SecantServiceWeb.Systems.Loader.status())'`.

A status page was considered and left out (see proposal.md, Out of scope): the person changing the directory has the log, and a page would show compiler messages, which quote source lines, to everyone who can open the UI. `Loader.status/0` is what such a page would read, so it can be added later without changing the loader.

### 10. The check command

`SecantService.Release.check_systems/1` calls `Application.load/1` (as `migrate/0` does: `eval` starts nothing and loads no application by itself), runs `Build.load/2` on a directory with no active build, prints the definitions or the diagnostics, and halts with status 0 or 1. Nothing is started, so no database or node is contacted.

`rel/overlays/bin/check_systems <dir>` wraps it. It sets a placeholder for each of `DATABASE_URL`, `SECRET_KEY_BASE` and `TOKEN_SIGNING_SECRET` that is unset, because `runtime.exs` raises without them:

    docker run --rm -v "$PWD/lib:/systems:ro" ghcr.io/bilchreis/secant-service /app/bin/check_systems /systems

Two uses: the CI of a repository holding definitions, without a Mix dependency on the service; and this repository's image build, on a sample directory before the image is pushed, so that a change to the release that drops the compiler is caught.

### 11. Trust and exposure

- Code in the directory runs inside the service with all its privileges. Whoever can write to the directory can run code on the server. The documentation says so, and says to mount it read-only into the container.
- The directory comes from the environment only. No request, form or node message reaches the loader; `Loader.reload/0` takes no arguments.
- Compiler messages, which can quote source lines, go to the log only.
- Sobelow may flag runtime compilation. If it does, the finding is skipped with this section as the reason.

### 12. Direction for the system views of #123

Not built here, recorded so this change does not get in their way:

- A view belongs to a system definition and a system instance (a node's local system name). There are no free-standing plugin pages; the requirement that the service uses directory code through system definitions only stays.
- One generic route hosts a view as a nested LiveView, so each view has its own subscriptions and a crash stays inside it. The host re-mounts it on a new generation, as the pages do here.
- Schematics in the style of MLZ's Spin are server-rendered SVG in HEEx, with values bound through the system's roles instead of device names.
- Cards stay function components; a LiveComponent only where a card needs local state.

Nothing in the loader depends on these: it loads modules and finds definitions, and a later change adds a callback to the definition.

## Risks / Trade-offs

- **A load is not atomic while it runs.** Modules go live as they compile, so for the length of a compile (a second or two; up to the time limit for a file that hangs) open pages can run a new role module against the old registry, and a failed load is only undone when it ends. → Syntax errors, the most common mistake, are caught before anything is compiled. The spec promises the state after a load has ended.
- **A page can reconnect during a load or a rollback.** A process executing a directory module at the instant its old version is purged is killed; the page reconnects and mounts again. → The window is one render. Accepted.
- **A card body that raises while rendering** takes the dashboard down for every node bound to that system, and the page crash-loops on reconnect. This includes a body calling a helper module whose file was removed. → The contract check catches wrong shapes, not render-time errors. Recovery is to fix or remove the file; the directory is reloaded within seconds and the pages recover. Isolating a body is not possible for a function component; the nested LiveView of the later views is.
- **Definitions in the directory are not compiled by this repository's CI.** A release can remove or change a function they call. → Such calls surface as warnings in the log at the first load, and the check command lets a definitions repository test against a new image before deploying it.
- **A reload while someone is typing a setpoint** discards the input on pages showing a node with systems. → Accepted; reloads are an operator's action.
- **Compiling uses CPU for a second or two.** → The schedulers stay preemptive; node processes keep running. Not measured on a loaded system; task 2.5 checks a recording across a reload.
- **`:ignore_module_conflict` is VM-wide.** While a load runs in dev, it also silences redefinition warnings of the code reloader's compiles. → Set only for the compile, and put back by the load process however the load ends.
- **The compiler prints errors to stderr** besides returning them. → The log entry is the one to read; tests capture stderr.
- **Every reload creates atoms and leaves purged code behind.** → Bounded by the size of the directory; old code is freed when purged.
- **Not supported from the directory:** colocated hooks and colocated JS (they are bundled at image build time) and implementations of protocols the release has consolidated. → Documented.
- **Dev mode:** Phoenix's code reloader recompiles the application's modules but not the directory's. After changing application code that definitions depend on at compile time (macros, structs), `touch` a definition file or call `Loader.reload/0`.
- **The container runs as `nobody`.** → The mounted directory must be readable by it; documented.

## Migration Plan

- **No database migration**; no hypertable is touched.
- Deploying the change alters nothing until `SECANT_SYSTEMS_DIR` is set.
- Rollback of a deployment: unset the variable and restart, or empty the directory (which unloads its definitions without a restart).
