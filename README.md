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

## SECoP systems

Nodes declare their SECoP systems in the `systems` node property (RFC-104).
*System definitions* give a schema custom dashboard cards and module plots
for its roles, and a view of the whole system: one page that shows and
operates all of its modules, live and, for any recorded session, at a moment
picked on a timeline. The *Systems* page (`/systems`) lists the systems of
the connected nodes and opens their views.

A deployment keeps its definitions as Elixir source in a directory of its
own (`SECANT_SYSTEMS_DIR`), which the running service compiles and reloads
when it changes. See the guides:

  * [System definitions](guides/system-definitions.md): writing definitions,
    loading them from a directory, checking a directory, and trust;
  * [System views](guides/system-views.md): writing a view, the widgets,
    writing single struct members, drawings, setups whose devices vary, and
    the historical view.

## Documentation

The documentation, with these guides and the moduledocs, is published at
<https://bilchreis.github.io/secant-service/> from `main`. Build it locally
with `mix docs` (open `doc/index.html`). The service is not a library and is
not published on Hex.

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
