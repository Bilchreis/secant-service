# Getting Started & Operations

This guide covers running `secant-service` in production with Docker Compose or
locally for development, connecting SECoP nodes, exporting recorded data, and
troubleshooting common setup issues.

## Running with Docker Compose

`docker-compose.yml` starts two services:

- **`db`**: `timescale/timescaledb:2.32.1-pg18` storing data under
  `./postgres-data`, bound to loopback `127.0.0.1:5433`.
- **`secop-service`**: `ghcr.io/bilchreis/secant-service:latest` using
  `network_mode: host` and serving `https://<host>:4001` (`PORT` in `.env`).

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
> handles authentication (see [Behind a proxy](#behind-a-proxy)). HTTPS keeps
> others from reading along, it does not decide who may open the pages.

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

## HTTPS and certificates

The service only talks HTTPS. A request with `http://` gets an error and no
content.

Without a certificate of yours, it makes a **self-signed** one at the first start,
valid for ten years, and keeps it over restarts and updates.

### The warning of the browser

Nobody has confirmed the self-signed certificate, so browsers show a warning like
"Your connection is not private". The connection is encrypted all the same. What
the browser can't tell is whether it really talks to your service, or to
somebody in the network who pretends to be it.

To continue, choose **Advanced** and then **Proceed** (Chrome, Edge) or **Accept
the Risk** (Firefox). The warning comes again after a while (in Chrome after about
a week), for every other address of the host, and in every other browser. Chrome
and Firefox are tested, Safari is not.

To get rid of the warning, or if a browser does not let you continue, use
[your own certificate](#your-own-certificate). Do that before many people use the
service: users should not learn to click such warnings away.

If the page of the warning has no way to continue and mentions **HSTS**, your
institute only allows trusted certificates for its domain. Open the service by
the IP address of the host then, or use your own certificate.

### Reaching the host without DNS

If the name of the host does not resolve in your network, use its IP address, or
its name with `.local`, as in `https://beamline.local:4001`. That name also stays
the same when the address changes. It needs no DNS server and no setting in the
network, but Avahi on the host:

```bash
sudo apt install avahi-daemon
```

Windows 10 and later, macOS and most Linux desktops can look up such names. It
does not work from another network segment (VLAN), in a Wi-Fi that isolates its
devices from each other, or where a firewall blocks UDP port 5353.

### Your own certificate

Ask your IT department for a certificate for the name of the host. Most want a
signing request, which this makes together with the private key:

```bash
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -subj "/CN=beamline.example.org" \
  -addext "subjectAltName=DNS:beamline.example.org" \
  -keyout key.pem -out request.csr
```

With the certificate they send back, followed by the intermediate certificates in
the same file:

1. Copy both files to a directory next to `docker-compose.yml`. The service runs
   as the user `nobody` (65534), which has to be able to read them. Copy the
   files themselves, not links to them, as Certbot has in its `live` directory.

   ```bash
   mkdir -p -m 755 certificate
   sudo install -o 65534 -m 444 cert.pem certificate/cert.pem
   sudo install -o 65534 -m 400 key.pem certificate/key.pem
   ```

2. Mount the directory in `docker-compose.yml`, not the single files: the
   container would not see it when these are replaced.

   ```yaml
       volumes:
         - secant-tls:/app/tls
         - ./certificate:/certificate:ro
   ```

3. Set both paths in `.env` and start the service with `docker compose up -d`:

   ```bash
   SSL_CERT_PATH=/certificate/cert.pem
   SSL_KEY_PATH=/certificate/key.pem
   ```

If the service can't read the files, it does not start and its log names the
file: `docker compose logs secop-service`. It does start with a key of another
certificate or an expired one, and records, but browsers refuse or warn. So check
it once with the command below.

**To renew it**, replace both files with the two `install` commands and let the
service read them again. Recordings and open pages are not affected:

```bash
docker compose exec secop-service /app/bin/secant_service rpc ':ssl.clear_pem_cache()'
```

Then check that it works, and with the new date. Always do this: if a new file
can't be used, or the key is not the one of the certificate, no new page can be
opened, and the service may not start the next time.

```bash
curl -kvsS -o /dev/null https://localhost:4001/dashboard 2>&1 |
  grep -E "expire date|< HTTP|curl:"
```

It has to show the new `expire date` and `200`. A line with `curl:` is an error.

### Scripts

A script has to be told to trust the self-signed certificate. Copy it once from
the host of the service:

```bash
docker compose cp secop-service:/app/tls/self-signed/cert.pem secant.pem
```

It is valid for the name of the host as `hostname` shows it, the same with
`.local`, `localhost`, and the IPv4 addresses the host had at the first start.
This lists them:

```bash
openssl x509 -in secant.pem -noout -ext subjectAltName
```

Use one of these in the address:

```bash
curl --cacert secant.pem -O -J https://beamline.local:4001/export/node/<uuid>
```

If none of them works, for example because the host has a new address, let `curl`
connect there and check the certificate for `localhost`:

```bash
curl --cacert secant.pem -O -J --connect-to localhost:4001:192.168.1.20:4001 \
  https://localhost:4001/export/node/<uuid>
```

To get a certificate with the present names, remove the old one. Every browser
then warns again, and scripts need the new file:

```bash
docker compose exec secop-service rm -r /app/tls/self-signed
docker compose restart secop-service
```

### Behind a proxy

A proxy can serve the standard port 443, ask for a login, or get certificates by
itself. It has to pass on the host name of the request and allow WebSockets, and
**use the same for the service as browsers use for the proxy**. Otherwise pages
open, but stay disconnected:

- Browsers open the proxy with `https://`: use `https://` for the service.
- Browsers open the proxy with `http://`: better change that to `https://`. If you
  can't, set `HTTPS=off` in `.env`. Everything is then sent unencrypted, which the
  service warns about in its log at every start.

For `https://` in nginx, which does not check the certificate of the service by
default:

```nginx
location / {
    proxy_pass https://127.0.0.1:4001;
    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
}
```

If the proxy asks for a login, block port 4001 for other computers. They could
get around the login there.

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

### The change to HTTPS

Earlier versions were opened with `http://`. After the update the service has the
same port, but only talks HTTPS. It starts without a change to `.env`,
`docker-compose.yml` or the firewall, and recordings continue as after any update.

- **Use `https://` in every address**, as in `https://<host>:4001`. The old address
  shows an error that does not say why (`ERR_INVALID_HTTP_RESPONSE`, "connection
  was reset"). Tell the users, and change bookmarks, links and scripts.
- **Open pages again**, also on wall displays. Those that were open during the
  update stay disconnected.
- **Accept the warning** about the certificate, see
  [HTTPS and certificates](#https-and-certificates). Scripts need the certificate,
  see [Scripts](#scripts).
- **A proxy in front** that browsers open with `https://` has to use `https://` for
  the service. For one that they open with `http://`, set `HTTPS=off`, which leaves
  all as it was. See [Behind a proxy](#behind-a-proxy).
- **Take over `stop_grace_period: 90s`** from the supplied `docker-compose.yml` if
  yours does not have it. Docker otherwise kills the service after 10 s, and one
  browser that is connected can make a stop take longer. The last readings are
  lost then. For this one update, stop the service with
  `docker compose stop -t 90 secop-service` before `docker compose up -d`.
- Take over `secant-tls` from the supplied `docker-compose.yml` in the same step:
  the line under `volumes:` of `secop-service` and the block at the end of the
  file. Without it the certificate is lost with `docker compose down`, and adding
  it later makes a new one.
- If your compose file sets another `user:` for the service, that user can't store
  the certificate, and the service does not start. Remove the line, or mount a
  directory at `/app/tls` that the user can write.
- Settings of the browser, such as the dark theme, have to be made again, as they
  belong to the old address.

**Going back** to the earlier version: set its number in `docker-compose.yml`
(`image: ghcr.io/bilchreis/secant-service:<version>`) and run `docker compose up -d`.
It is opened with `http://` again. If pages then stay disconnected, clear the
cookies of the host in the browser.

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
- **Ophyd class**: `GET /export/node/:uuid/ophyd` (also available via the
  **ophyd class** button in the node header, with Advanced on) — generates the
  ophyd-async device class of a node with `secop-ophyd`, as a `.py` file.

## Data retention & lifecycle

Recorded sessions move through these states:

1. **`active`**: Recording, or waiting for its node to come back. Shown as *Live*.
2. **`processed`**: The node was closed or has a new description. An hourly job
   counts the stored values. Shown as *Finished*.
3. **`archived`**: The values are counted. Also shown as *Finished*.
4. **`trashed`**: Scheduled nightly (`02:00` UTC) for non-favourite archived
   sessions that ended more than `DATA_RETENTION_DAYS` ago (default `30`).
   Can also be triggered manually from `/browse`.
5. **Purged (deleted)**: Scheduled nightly (`03:00` UTC) for sessions that have
   been in the trash for more than `TRASH_RETENTION_DAYS` (default `7`),
   permanently removing the session and its readings.

Restoring a session from the trash, or changing its star, starts its retention
period again.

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
   With `DEV_LAN=1 mix phx.server` it can also be reached from the local network.
5. Before opening a PR, run `mix precommit`. It runs all checks and tests.

## Troubleshooting

- **The page can't be opened, or "invalid response"**: use `https://`, not
  `http://`. If that fails too, look at `docker compose logs secop-service`: the
  service does not start when its port is taken or its certificate can't be read.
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
  production Compose uses Postgres on `5433` and `https` on `4001` (override via
  `PORT`).
- **Nodes are not discovered automatically**:
  Confirm UDP port `10767` is not blocked by a host firewall, that the container
  uses `network_mode: host` on Linux, or connect directly by `host:port` via
  **Connect node** on `/dashboard`.
