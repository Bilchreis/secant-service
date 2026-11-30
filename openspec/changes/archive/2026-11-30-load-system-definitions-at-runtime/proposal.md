# Proposal

## Why

System definitions (the custom cards and module plots of #190) are compiled into the application: `SecantServiceWeb.Systems` only finds modules of the `:secant_service` app, so every definition has to live in this repository and ship with a release. Two things follow that we do not want:

- Institute-specific definitions (HZB's instruments first) would accumulate in the main repository.
- Adding or changing a definition means building a new image and restarting the service, which interrupts every recording.

This change lets a deployment keep its definitions as Elixir source in a directory of its own, which the running service compiles and reloads. It is also the base for the dedicated system views of #123, which should be addable the same way.

## What Changes

- **A definitions directory.** The setting `SECANT_SYSTEMS_DIR` names a directory of Elixir source files (`.ex`). The service compiles them itself, against the code it is running, and uses the system definitions they contain alongside the built-in ones. Without the setting nothing changes.
- **Reload without restart.** The service watches the directory. A changed, added or removed file starts a load within a few seconds: definitions are replaced, new ones appear, removed ones go away. Node connections and recordings are not touched.
- **A failed load leaves nothing behind.** Once a load has ended, either the whole directory is in effect or the previously loaded definitions are, exactly as they were. A syntax error, a compile error, a definition that breaks the contract, or a module that would replace one of the service's own all end that way. The service also starts normally with a broken or missing directory.
- **Open pages follow.** A dashboard or data-browser page showing a node with systems reloads itself in place after a successful load, keeping the selected node and module.
- **Directory definitions come first.** A definition from the directory is tried before a built-in one for the same system, so a deployment can replace a shipped card or plot.
- **Logged results.** Every load is logged once, with its errors or warnings by file and line.
- **A check command.** The release can check a directory without starting the service, for use in the CI of a repository that holds definitions, and in this repository's image build to prove the release can still compile them.
- **Documentation** for writing definitions outside this repository: layout, deployment with Docker, what code in the directory may rely on, and the trust model.

Tried before writing this, on a release built from `main`: it compiles and reloads HEEx function components, a LiveComponent and a LiveView from source. Elixir 1.20's compiler puts each module in effect as soon as it compiles, also when a later file fails, so a failed load is undone from the bytecode of the last good one; that restore was tried too.

### Out of scope

- **The dedicated system views of #123.** The direction is agreed and recorded in design.md: one generic route hosts a view as a nested LiveView, views are reachable only through a system definition, and schematics are server-rendered SVG. They come in their own change.
- **A status page.** A page listing the definitions in use and the last load's errors was considered. The log covers both goals, and such a page would show compiler messages with source lines to everyone who can open the UI, which has no login. The loader offers the same information on request, so a page can follow, best together with the system views.
- **Plugin JavaScript.** Code in the directory can use every hook already in the bundle through the existing components. A hook that loads plugin-provided JS is a separate change, with its own security rules.
- **Plugin styles.** No stylesheet is loaded from the directory and no class safelist is added. Until then a body uses the card helper components, classes the application already uses, inline styles, and the theme's CSS variables.
- **An API version contract.** Code in the directory is compiled against the running service, and the load reports calls to functions that no longer exist. A declared, versioned plugin API is left until external definitions exist to show what it must cover.
- **An atomic switch.** While a load runs, parts of it are already in effect; only the state after it has ended is guaranteed.
- **Loading from anything but a local directory.** No upload through the web UI, no fetching from git or a URL. Getting files into the directory is the deployment's job.
- **Precompiled plugins** (`.beam` files or archives), other languages, and sandboxing of untrusted authors.
- **Ash resources, migrations, routes and supervised processes from the directory.** The service uses code there through system definitions only.
- **Shipping production definitions**, here or as a template repository.

## Capabilities

### New Capabilities

- `runtime-system-definitions`: loading system definitions from a directory of source files into the running service: what is loaded and when, reloading on change, what a failed load leaves in place, protection of the service's own modules, how open pages follow, what is logged, and the check command.

### Modified Capabilities

- `system-module-cards`: *Finding system definitions* gains the definitions directory as a second source, and *Matching a role definition to a module* gains the order between directory and built-in definitions. The capability lives in the unarchived change `add-system-module-cards` (`openspec/specs/` is still empty), as `plot-recording-gaps` did when it was modified; that change has to be archived before this one.

## Impact

- **New web modules** under `SecantServiceWeb.Systems`: a loader process (watching, deciding when to load), a load process (one load from start to commit or rollback) and a stateless build module (scan, name check, compile, contract check, rollback).
- **`SecantServiceWeb.Systems`**: `configured/0` includes the directory's definitions, ahead of the built-in ones.
- **Supervision tree**: a small supervisor for the loader, started only when a directory is configured and never restarted by the root supervisor, so a failing loader cannot restart the application. Loads run as processes under the existing `SecantService.TaskSupervisor`.
- **`DashboardLive` and `NodeBrowserLive`**: subscribe to the loader's topic and re-mount on a successful load.
- **A new topic** in `SecantService.Topics`.
- **Configuration**: `SECANT_SYSTEMS_DIR` in `config/runtime.exs`, `.env.example` and `docker-compose.yml` (a commented volume).
- **CI**: the image build runs the check command in the built image before it is pushed.
- **No database migration**, no new page or route, no change to recording, node services, `PlotDB` or the chart hooks. No new dependency: the compiler is already part of the release.
