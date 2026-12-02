# ![# secant-service](https://github.com/Bilchreis/secant-service/blob/main/priv/static/images/secant-service.svg)

To start your Phoenix server:

  * Start the development database with `docker compose -f compose.dev.yml up -d`
  * Run `mix setup` to install and setup dependencies
  * Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

## Database

Parameter values are stored in [TimescaleDB](https://docs.tigerdata.com/)
hypertables with compression, so Postgres needs the `timescaledb` extension
installed and preloaded (`shared_preload_libraries = 'timescaledb'`). The
migrations fail on a plain Postgres.

`compose.dev.yml` runs one for development: the official
`timescale/timescaledb` image (Postgres 18 + TimescaleDB, telemetry off) on
`127.0.0.1:5435`, which is where `config/dev.exs` and `config/test.exs` connect
by default. It restarts with Docker and keeps its data in the
`secant-pgdata-pg18` volume. It is a separate
compose project from `docker-compose.yml`, so the two never share containers
or data.

To use your own Postgres with TimescaleDB instead, set `PGPORT` to its port
(e.g. `export PGPORT=5432`).

The production setup in `docker-compose.yml` uses the same image.

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## System definitions from a directory

Custom dashboard cards and module plots for SECoP systems are *system
definitions* (`SecantServiceWeb.SystemDefinition` and
`SecantServiceWeb.SystemRole`). Besides the ones built into the service, a
deployment can keep its own as Elixir source in a directory, outside this
repository. The running service compiles them and loads them again when they
change, without a rebuild or restart; node connections and recordings carry
on.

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

### Writing definitions

A definition from the directory is written exactly like a built-in one
(see the moduledocs of `SecantServiceWeb.SystemDefinition` and
`SecantServiceWeb.SystemRole`). Code there may rely on:

  * the two behaviours, and the assigns a card body receives;
  * the card helpers in `SecantServiceWeb.Systems.Components`, which also
    bring the existing chart and sparkline hooks;
  * the plot structs `SecantService.PlotDB.LinesPlot`, `ArrayPlot`, `Trace`
    and `LabelSource`;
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

### Loading and reloading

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

A card body that raises while rendering breaks the dashboard of the nodes
bound to that system until the file is fixed or removed; that is picked up
within seconds like any change.

In development, Phoenix's code reloader recompiles the application but not
the directory. After changing application code that definitions use at
compile time (macros, structs), `touch` a definition file.

### Checking a directory

The image can check a directory without starting the service (no database,
no nodes), for the CI of a repository of definitions or before upgrading:

    docker run --rm -v "$PWD/lib:/systems:ro" ghcr.io/bilchreis/secant-service:latest /app/bin/check_systems /systems

It prints the definitions found or the errors, and exits with status 0 only if
the directory loads.

### Trust

Code in the directory runs inside the service with all its privileges:
whoever can write to the directory can run code on the server. Mount it
read-only and keep it under the same control as the service's configuration.
The checks above guard against mistakes, not against a hostile author.

## System views

A system definition can also give a *view* of the whole system: one page per
SECoP system that shows and operates all of its modules together. The
*Systems* page (`/systems`) lists every system of the connected nodes; a
system whose definition gives a view opens live at
`/systems/<host:port>/<local name>`, and any recorded session, including one
still recording, at `/browse/node/<session uuid>/systems/<local name>`, read-only,
with a timeline to pick or play back a moment (`?at=<ISO 8601 time>`); its
plots mark that moment and follow it, 20 minutes around it until zoomed. The
node headers on the dashboard and in the data browser link each system to
its view.

A definition gives a view per schema version with the optional callback
`view/1`. It declares the roles it reads, with their parameters (`required`
ones must be present for the view to match, `optional` ones are shown as
missing when absent), the commands it may run, and a body built from the
widgets in `SecantServiceWeb.SystemView.Widgets`. Roles can reach into
subsystems: `X.current` is role `current` of the subsystem in role `X`.

For a synoptic view of a setup whose devices vary between experiments, make
each device's roles optional and draw its part only when it is there:
`<div :if={present?(@sys, "ftir.concentration")}>…</div>`. A role is absent
when the node's `systems` property leaves it out or names a module the node
does not have.

```elixir
def view(0) do
  %SecantServiceWeb.SystemView{
    required: %{"current" => ["value", "target", "status"]},
    optional: %{"voltage" => ["value"]},
    commands: %{"current" => ["stop"]},
    body: &body/1
  }
end

def body(assigns) do
  ~H"""
  <.sv_status sys={@sys} role="current" />
  <.sv_value sys={@sys} role="current" param="value" />
  <.sv_input sys={@sys} role="current" param="target" label="Set current" />
  <.sv_command sys={@sys} role="current" command="stop" />
  <.sv_plot sys={@sys} role="current" />
  """
end
```

Widgets address a parameter and, optionally, a member path into it:
`path="valves.v3"` is member `v3` of struct member `valves`, `path="composition.2"`
the third element of an array. The same body renders the live and the
recorded state. Values can also be placed in an SVG drawing, e.g. a valve
manifold whose valves are the members of one struct parameter:

```elixir
<svg viewBox="0 0 240 60">
  <.sv_svg_state :for={{v, x} <- [{"v1", 60}, {"v2", 120}, {"v3", 180}]}
    sys={@sys} role="manifold" param="valves" path={v}>
    <rect x={x - 10} y="20" width="20" height="20" class="sv-shape" />
  </.sv_svg_state>
</svg>
```

A state group carries its value's state in `data-state` (`on`/`off`, an enum
member's name, or a status), shapes with the class `sv-shape` are coloured by
it, and clicking the group toggles a writable bool. `test/fixtures/systems_sample`
holds both examples as complete definitions.

**Writing a single member.** When every other member of each struct on the
path is listed in the datainfo's `optional`, only that member is sent
(`{"v3": true}`). Otherwise the service reads the parameter's current value
fresh from the node, replaces the member, checks the whole value against the
datainfo and sends it. A change another client makes between that read and
the node applying ours is overwritten, so schemas that want safe member
writes should mark members optional.

**What the server refuses.** A view writes and runs only what it declares:
the server checks every write against the view (declared parameter or
command, a path that fits the datainfo, not read-only, the node connected
and still on the page's session) whatever the browser sends, validates
values and command arguments against their datainfo, and sends them as JSON.

Don't declare long arrays (spectra) in a view: the historical view reads
every declared parameter whole at every chosen time. Show them with
`sv_plot`, which loads its plot's own parameters.

## Releasing

Bump `@version` in `mix.exs` and merge to `main`. The release workflow then
runs the CI checks, pushes the Docker image tagged `<version>` and `latest`, and
creates the `v<version>` tag and GitHub release. Pushes that don't change the
version release nothing.

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
