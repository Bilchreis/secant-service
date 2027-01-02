# ![secant-service](https://github.com/Bilchreis/secant-service/blob/main/priv/static/images/secant-service.svg)

A web interface and data historian for [SECoP](https://sampleenvironment.github.io/secop-site/)
(Sample Environment Communication Protocol) nodes.

`secant-service` discovers and connects to SEC nodes over TCP, builds live
controls directly from each node's self-description, streams parameter updates
to the browser, and stores every reading in [TimescaleDB](https://docs.tigerdata.com/)
for interactive plotting and export.

## Key features

- **Live dashboard (`/dashboard`)**: Automatic UDP broadcast discovery (port
  `10767`) plus manual `host:port` connections, dynamically generated module
  cards, parameter controls, commands, live plots, and acquisition progress.
- **Recordings (`/browse`)**: Browse active, archived, trashed, and
  favourited recording sessions, or every recorded system
  (`/browse/systems`); inspect historical plots (with TimescaleDB
  continuous aggregates and recording-gap markers); download per-parameter CSV,
  full-session NeXus (HDF5), or generated `ophyd` Python classes.
- **SECoP systems (`/systems`)**: Custom cards, module plots, and live +
  historical whole-system views driven by RFC-104 `systems` declarations and
  hot-reloaded Elixir definitions (`SECANT_SYSTEMS_DIR`).
- **Background checks**: Automatic SECoP conformance checking (`secop-check`),
  schema repository link resolution, and scheduled data retention / cleanup.

## Quick start (Docker Compose)

> [!IMPORTANT]
> Authentication is not currently enforced on web or export routes. Run
> `secant-service` on a trusted lab network or behind an authenticating reverse
> proxy.

1. Copy `.env.example` to `.env` and replace the placeholder secrets
   (`docker compose` refuses to start while `POSTGRES_PASSWORD`,
   `SECRET_KEY_BASE` or `TOKEN_SIGNING_SECRET` is unset):

   ```bash
   cp .env.example .env
   # Generate random 64-byte secrets for SECRET_KEY_BASE and TOKEN_SIGNING_SECRET:
   openssl rand -base64 48
   openssl rand -base64 48
   ```

2. Start TimescaleDB and `secant-service`:

   ```bash
   docker compose up -d
   ```

3. Open <https://localhost:4001>, or from another computer
   `https://<host>:4001`. The browser warns about the certificate, as the service
   has made it itself: continue anyway. What the warning means and how to use
   your own certificate is described in
   [HTTPS and certificates](guides/getting-started.md#https-and-certificates).

Run only one `secant-service` per database: two would connect to the same nodes
and record everything twice. A second one on the same port stops by itself; one
on another port or host does not.

### Updating and restarting

```bash
docker compose pull
docker compose up -d
```

This stops the old version, then starts the new one. It can be done during an
experiment: every node is connected again and recorded into the same session,
with a gap for the time in between. Restart with
`docker compose restart secop-service`.

The time the service gets for a clean stop is set in `docker-compose.yml`
(`stop_grace_period`). If yours does not have it yet, take over the line. The
running container still has the old limit of 10 s, which can lose the last
readings, so for this one update stop it yourself before `docker compose up -d`:

```bash
docker compose stop -t 90 secop-service
```

**Coming from a version that was opened with `http://`:** the address now starts
with `https://`, on the same port. The old one shows an error. Bookmarks, scripts,
wall displays and a proxy in front have to be changed, and `stop_grace_period`
should be in your compose file, see
[The change to HTTPS](guides/getting-started.md#the-change-to-https).

What continues a recording and what ends it is described in
[Restarts and updates](guides/getting-started.md#restarts-and-updates).

**Linux vs. macOS / Windows networking:** `docker-compose.yml` uses
`network_mode: host` so SECoP UDP broadcast discovery (port `10767`) reaches the
physical LAN. On Linux this exposes the web UI directly on host port `4001` and
TimescaleDB on `127.0.0.1:5433`. On macOS and Windows Docker Desktop, host
networking does not forward LAN broadcasts the same way — map port `4001`
explicitly and connect nodes manually via **Connect node** on `/dashboard`.

## Try it without hardware (FRAPPY simulator)

You can run a simulated SECoP cryostat locally using
[FRAPPY](https://github.com/SampleEnvironment/frappy):

```bash
uvx --from frappy-core==0.20.9 frappy-server -c cryo -p 10769
# or, with pipx:
# pipx run --spec frappy-core==0.20.9 frappy-server -c cryo -p 10769
```

`secant-service` will either discover the simulated node automatically or you
can add `127.0.0.1:10769` via **Connect node** on `/dashboard`.

## Local development

### Prerequisites

- **Erlang / Elixir**: versions pinned in `.tool-versions` (Erlang `29.0.1`,
  Elixir `1.20.1`).
- **Docker**: for the TimescaleDB development database (`compose.dev.yml`).
- **Node.js & npm**: installs `echarts` in `assets/` and runs the JS chart unit
  tests.
- **Git & internet access on first compile/boot**: `pythonx` automatically
  fetches Python 3.13 and installs `secop-check`, `secop-ophyd`, and
  `secop-to-nexus` via `uv` into its cache. Subsequent starts use the local
  cache.

### Setup & run

```bash
# 1. Start TimescaleDB on 127.0.0.1:5435 (separate from production compose)
docker compose -f compose.dev.yml up -d

# 2. Fetch Elixir + JS dependencies, create/migrate the database, build assets
mix setup

# 3. Start the Phoenix dev server on http://localhost:4000
mix phx.server
```

The dev server can only be reached from your own machine. To open it from a
phone or another computer in the local network, start it with
`DEV_LAN=1 mix phx.server`. Anyone in that network can then use it, without a
login or encryption.

To use an existing Postgres instance that already has the `timescaledb`
extension preloaded (`shared_preload_libraries = 'timescaledb'`), override the
port with `export PGPORT=5432`. Plain Postgres without TimescaleDB will fail
during migrations.

### Checks & tests

```bash
# Full precommit check (compile --warnings-as-errors, deps.unlock, usage_rules,
# format, credo --strict, ash.codegen --check, dialyzer, JavaScript and Elixir tests)
mix precommit

# JavaScript chart & timeline unit tests (no browser required)
node --test assets/js/*.test.mjs assets/js/charts/*.test.mjs

# Build ExDoc documentation locally (output in doc/index.html)
mix docs --warnings-as-errors
```

End-to-end reconnect tests (`:frappy`) run automatically when `frappy-server`
or `uvx` is on `PATH` and are skipped locally otherwise.

## Configuration

| Variable | Default | Where | Purpose |
| --- | --- | --- | --- |
| `DATABASE_URL` | *(required)* | prod | Postgres/TimescaleDB connection URI (`ecto://USER:PASS@HOST:PORT/DB`) |
| `SECRET_KEY_BASE` | *(required)* | prod | Phoenix cookie/session signing secret (`mix phx.gen.secret`) |
| `TOKEN_SIGNING_SECRET` | *(required)* | prod | AshAuthentication token signing secret |
| `PORT` | `4000` (`4001` in Compose) | prod | Port of the web UI, HTTPS only |
| `HTTPS` | `on` | prod | `off` serves plain HTTP on `PORT` instead, unencrypted |
| `SSL_CERT_PATH` | self-signed in the image | prod | Absolute path of your own certificate (PEM, followed by the intermediate ones) |
| `SSL_KEY_PATH` | self-signed in the image | prod | Absolute path of its private key (PEM, without a password) |
| `PHX_HOST` | `example.com` | prod | Public hostname used in generated URLs |
| `PHX_SERVER` | unset (`true` in image) | release | Starts the web server when set |
| `POOL_SIZE` | `10` | prod | Ecto database connection pool size |
| `ECTO_IPV6` | unset | prod | Enable IPv6 database sockets (`true` or `1`) |
| `DNS_CLUSTER_QUERY` | unset | prod | Optional DNS cluster discovery query |
| `DATA_RETENTION_DAYS` | `30` | prod | Days before non-favourite archived sessions move to trash |
| `TRASH_RETENTION_DAYS` | `7` | prod | Days before trashed sessions are permanently purged |
| `SECANT_SYSTEMS_DIR` | unset | dev/prod | Directory of hot-reloaded SECoP system definition `.ex` files (empty string disables dev default) |
| `LOG_LEVEL` | `info` | dev/prod | Log level: `debug`, `info`, `notice`, `warning` or `error` (`debug` adds per-request SECoP traffic and UI events) |
| `PGPORT` | `5435` | dev/test | Local TimescaleDB port used by `config/dev.exs` and `config/test.exs` |

See the [Getting Started & Operations guide](guides/getting-started.md) for
data exports, retention lifecycle details, Docker networking, and
troubleshooting.

## SECoP systems

Nodes declare their SECoP systems in the `systems` node property (RFC-104).
*System definitions* provide custom dashboard cards, module plots, and live +
historical whole-system views:

- [Getting started & operations](guides/getting-started.md): running in Docker
  or locally, connecting nodes, exports, retention, and troubleshooting.
- [System definitions](guides/system-definitions.md): writing definitions,
  loading from `SECANT_SYSTEMS_DIR`, checking a directory, and trust.
- [System views](guides/system-views.md): writing views, widgets, single-member
  writes, SVG drawings, and historical playback.
- [Glossary](guides/glossary.md): what the words of this project mean.

## Documentation & releasing

Full documentation (guides and moduledocs) is published from `main` to
<https://bilchreis.github.io/secant-service/>.

To cut a release, bump `@version` in `mix.exs` and merge to `main`. The release
workflow runs CI checks, pushes the Docker image tagged `<version>` and
`latest`, and creates the `v<version>` tag and GitHub release.
