# Getting Started & Operations

This guide covers running `secant-service` in production with Docker Compose or
locally for development, connecting SECoP nodes, exporting recorded data, and
troubleshooting common setup issues.

## Running with Docker Compose

`docker-compose.yml` starts two services:

- **`db`**: `timescale/timescaledb:2.32.1-pg18` storing data under
  `./postgres-data`, bound to loopback `127.0.0.1:5433`.
- **`secop-service`**: `ghcr.io/bilchreis/secant-service:latest` using
  `network_mode: host` and listening on `PORT` (default `4001` in `.env.example`).

### Secrets & environment setup

Never run in production with the placeholder values in `.env.example`:

1. Copy `.env.example` to `.env` and replace `POSTGRES_PASSWORD`,
   `SECRET_KEY_BASE`, and `TOKEN_SIGNING_SECRET` with freshly generated values
   (at least 64 random bytes for the signing secrets).
2. Start the stack with `docker compose up -d`. Both services read `.env`;
   `DATABASE_URL` is built from `POSTGRES_USER`, `POSTGRES_PASSWORD` and
   `POSTGRES_DB`, and Compose refuses to start while a required secret is unset.

> #### Network security & authentication
>
> `AshAuthentication` resources are scaffolded in the codebase (which is why
> `TOKEN_SIGNING_SECRET` is required at boot), **but authentication is not
> currently enforced on web or export routes**. Deploy `secant-service` on a
> trusted instrument/lab network or place it behind a reverse proxy that
> handles authentication and TLS.

### SECoP discovery & Docker networking

SECoP nodes announce themselves via UDP broadcast on port **10767**. On Linux,
`network_mode: host` allows `secant-service` to send and receive these
broadcasts on the host's LAN interfaces directly. Because host networking
disables Docker's embedded DNS, `secop-service` connects to TimescaleDB via
`localhost:5433` rather than the `db` service hostname.

On **macOS and Windows** (Docker Desktop), containers run inside a VM so host
networking does not bridge LAN UDP broadcasts. Instead:

- Remove `network_mode: host`, map `"4001:4001"` on `secop-service`, and set
  `DATABASE_URL=ecto://postgres:<password>@db:5432/secant_service_db`.
- Connect to SEC nodes manually using **Connect node** on `/dashboard`.

## Connecting SECoP nodes

- **Automatic discovery**: Click **Scan** on `/dashboard` (or wait for the
  periodic scan) to discover SECoP nodes responding to UDP port `10767`.
- **Manual connection**: Click **Connect node** and enter the node's `host` and
  `port` (e.g. `127.0.0.1` and `10769`).
- **Simulated node without hardware**: Run FRAPPY's demo cryostat:

  ```bash
  uvx --from frappy-core==0.20.9 frappy-server -c cryo -p 10769
  ```

The first connection creates an **active** recording session. It stays active
while the node is disconnected, and continues when the node is back. If the
node's description has changed by then, the previous session is archived and a new
session starts.

## Restarts and updates

The service can be stopped, updated or killed while it records. When it starts
again, it connects to the node of every active session by itself, also to those
that were connected by hand, and records each into the **same session**. The time
in between is a gap in the plots. Readings a node sent during it are not
recorded, except for acquisition data that the node still holds.

A session **ends** when

- the node's description has changed, also while the service was stopped: a new
  session starts;
- the node is closed on `/dashboard`.

**Close nodes that are gone.** A restart does not remove them: they stay on
`/dashboard` as disconnected, the service keeps trying to reach them, and their
sessions stay active and are never cleaned up. A node can only be closed while it
is disconnected.

**A clean stop** stores all readings received so far. The supplied
`docker-compose.yml` allows 90 s for it (`stop_grace_period`). A container started
in another way needs `docker stop -t 90`. If the service is killed, the readings
it had not stored yet are lost, and the recording ends at most some seconds before
that.

**One service per database.** Two services on one database connect to the same
nodes and record everything twice, into the same sessions. A second one on the
same port stops by itself, but on another port or host nothing prevents it. Do not
start a newer version next to a running one either: it changes the database
before it notices the other. `docker compose up -d` stops the old one first.

> #### A copy of the database connects to the real nodes {: .warning}
>
> A service started on a restored backup connects to the node of every active
> session in it, also when discovery is off. To look at a backup on another
> machine, archive these sessions before you start the service on it:
>
> ```sql
> UPDATE sec_nodes SET state = 'processed' WHERE state = 'active';
> ```
>
> Nodes in the network of that machine are still found by discovery, and then
> recorded into new sessions.

## Exporting recorded data

Every parameter reading is stored in TimescaleDB hypertables and can be
downloaded at any time (even while a session is still active):

- **Parameter CSV**: `GET /export/parameter/:id` — downloads UTC ISO 8601
  timestamps and values (non-scalar values are JSON-encoded). Optional `from`
  and `to` query parameters (Unix milliseconds) restrict the time range.
- **Full-session NeXus (HDF5)**: `GET /export/node/:uuid` (also available via
  the **NeXus** button in the node header) — exports all modules and readings of
  a session as a `.nxs` file. Accepts the same optional `from`/`to` parameters.
- **Ophyd class**: When `secop-ophyd` succeeds for a node, the node header
  provides a direct `.py` download button.

## Data retention & lifecycle

Recorded sessions move through four states:

1. **`active`**: Recording, or waiting for its node to come back.
2. **`archived`**: The node was closed or has a new description, and the
   background storage-size calculation is complete.
3. **`trashed`**: Scheduled nightly (`02:00` UTC) for non-favourite archived
   sessions whose `updated_at` is older than `DATA_RETENTION_DAYS` (default `30`).
   Can also be triggered manually from `/browse`.
4. **Purged (deleted)**: Scheduled nightly (`03:00` UTC) for trashed sessions
   older than `TRASH_RETENTION_DAYS` (default `7`), permanently removing the
   session and its readings.

Mark important sessions with the **favourite** star on `/browse` to exempt them
from automatic cleanup.

## Local development workflow

1. Ensure Erlang & Elixir match `.tool-versions` and Node.js/npm are installed.
2. Start the isolated dev database (`127.0.0.1:5435`, separate Docker Compose
   project `secant-service-dev`):

   ```bash
   docker compose -f compose.dev.yml up -d
   ```

3. Run `mix setup` (fetches Elixir deps, runs `npm install` in `assets/`,
   creates and migrates the TimescaleDB database, and builds CSS/JS bundles).
4. Start the dev server with `mix phx.server` and open <http://localhost:4000>.
5. Before opening a PR, run `mix precommit`. It runs all checks and tests.

## Troubleshooting

- **Migrations fail with `extension "timescaledb" is not available`**:
  `secant-service` requires TimescaleDB (`shared_preload_libraries = 'timescaledb'`),
  not plain Postgres. Use `compose.dev.yml` or a Postgres server with
  TimescaleDB installed and preloaded.
- **esbuild fails with `Could not resolve "echarts"`**:
  Run `npm --prefix assets install` (also run by `mix setup`).
- **Slow first boot or `pythonx` / `uv` download errors**:
  On first start, `pythonx` downloads Python 3.13 and installs `secop-check`,
  `secop-ophyd`, and `secop-to-nexus` from GitHub. Ensure `git` and internet
  access are available for the first run (in Docker, these are pre-baked into
  the image at build time).
- **Port conflict on `5433`, `5435`, `4000`, or `4001`**:
  Dev uses Postgres on `5435` (override via `PGPORT`) and Phoenix on `4000`;
  production Compose uses Postgres on `5433` and Phoenix on `4001` (override via
  `PORT`).
- **Nodes are not discovered automatically**:
  Confirm UDP port `10767` is not blocked by a host firewall, that the container
  uses `network_mode: host` on Linux, or connect directly by `host:port` via
  **Connect node** on `/dashboard`.
