# System definitions

Nodes declare their SECoP systems in the `systems` node property
(RFC-104): each entry names a system schema (`"PowerSupply:0"`) and binds
the schema's roles to modules or to other entries (subsystems). The service
reads these declarations from every node. *System definitions* tell it what
to do with a schema:

  * a custom dashboard card and module plot for each role it defines
    (`SecantServiceWeb.SystemRole`), used for every module bound to that
    role;
  * a view of the whole system, live and recorded (see the
    [System views](system-views.md) guide).

A definition is a module implementing `SecantServiceWeb.SystemDefinition`:

```elixir
defmodule HZB.Systems.PowerSupply do
  @behaviour SecantServiceWeb.SystemDefinition

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{"current" => HZB.Systems.PowerSupply.Current}
end
```

Definitions are built into the service (modules under
`SecantServiceWeb.Systems.`, found without registration) or, more usually,
kept by a deployment in a directory of its own, described below.

## Definitions from a directory

A deployment can keep its definitions as Elixir source in a directory,
outside this repository. The running service compiles them and loads them
again when they change, without a rebuild or restart; node connections and
recordings carry on.

Set `SECANT_SYSTEMS_DIR` to the directory. Every `.ex` file below it, at any
depth, is compiled; nothing else is read, and files and directories whose
names start with a dot (such as `.git`) are skipped. Point it at a directory
that holds only definition sources, for example the `lib/` of a repository of
definitions. Module names may be anything the service does not use itself,
e.g. `HZB.Systems.PowerSupply`.

With Docker, mount a directory read-only and name a subdirectory of it, as the
commented lines in `docker-compose.yml` and `.env.example` show
(`./systems` mounted at `/systems`, definitions in `/systems/current`).
Mount the parent rather than the definitions directory itself: a bind mount
keeps the directory it mounted, so a directory swapped in on the host by a
rename is only seen inside a mounted parent. The container runs as `nobody`,
which must be able to read the files.

## Writing definitions

A definition from the directory is written exactly like a built-in one
(see the moduledocs of `SecantServiceWeb.SystemDefinition` and
`SecantServiceWeb.SystemRole`). Code there may rely on:

  * the two behaviours, and the assigns a card body receives;
  * the card helpers in `SecantServiceWeb.Systems.Components`, which also
    bring the existing chart and sparkline hooks;
  * the plot structs `SecantService.PlotDB.LinesPlot` (lines on one panel
    or on several stacked panels, optionally as stacked areas), `ArrayPlot`,
    `Trace` and `LabelSource`;
  * for styling: those helpers, classes the application already uses, inline
    styles and the theme's CSS variables. No stylesheet is loaded from the
    directory, so other Tailwind classes may not exist.

Not supported from the directory: routes, scripts and stylesheets, Ash
resources, migrations and supervised processes, colocated hooks and JS (they
are bundled when the image is built), implementations of protocols the release
consolidates, and `@on_load` functions. The service uses directory code only
through the system definitions found there.

A definition from the directory is tried before a built-in one for the same
system, so a deployment can replace a shipped card or plot. A role the
directory's definition does not cover still gets the built-in one.

## Loading and reloading

The directory is loaded when the service starts and scanned every two
seconds. A change is loaded once the directory has stayed the same for one
scan, so within about four seconds. A copy that pauses longer than a scan can
be loaded halfway, so replace the directory in one step where you can: check
out or unpack next to it, then switch to it at once. `current` can be a
relative symbolic link, swapped in one step with
`ln -s releases/v2 tmp && mv -T tmp current` (with Docker, inside the mounted
parent, see above; an absolute link would point outside the container).

Once a load has ended, either the whole directory is in effect or, after a
failure, exactly what was loaded before. A syntax or compile error, a
definition that breaks its contract (a missing callback, a callback that
raises or returns the wrong shape), a module named like one of the service's
own, and a load running longer than a minute all fail. While a load runs,
some of its modules may already be in use. A directory that failed is not
tried again until it changes. The service starts normally with a missing or
broken directory.

After a successful load, open dashboard and data-browser pages showing a node
with systems re-mount in place, keeping node and module; their plot reloads
and unsaved input is lost. A page may also reconnect during a load.

Every load is logged once, with errors or compiler warnings by file and line
(calls to functions the service no longer has show up as warnings). The same
is available on request:

    bin/secant_service rpc 'IO.inspect(SecantServiceWeb.Systems.Loader.status())'

The files are compiled one after the other where one refers to another's
modules, so a function, macro or struct added to a shared module can be used
by other files in the same change. References that the source does not name,
such as a computed module name, are not seen: a file using one while it
compiles may get the previous version until the next load.

A card body that raises while rendering breaks the dashboard of the nodes
bound to that system until the file is fixed or removed; that is picked up
within seconds like any change.

In development, the `lib/` of a secant-systems checkout next to this one
(`../secant-systems/lib`) is loaded by default; `SECANT_SYSTEMS_DIR` names
another directory, or turns loading off when set empty. Phoenix's code
reloader recompiles the application but not the directory. After changing
application code that definitions use at compile time (macros, structs),
`touch` a definition file.

## Checking a directory

The image can check a directory without starting the service (no database,
no nodes), for the CI of a repository of definitions or before upgrading:

    docker run --rm -v "$PWD/lib:/systems:ro" ghcr.io/bilchreis/secant-service:latest /app/bin/check_systems /systems

It prints the definitions found or the errors, and exits with status 0 only if
the directory loads.

## Trust

Code in the directory runs inside the service with all its privileges:
whoever can write to the directory can run code on the server. Mount it
read-only and keep it under the same control as the service's configuration.
The checks above guard against mistakes, not against a hostile author.
