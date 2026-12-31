# Proposal

## Why

The service talks plain HTTP, so everything between a browser and the service can be read and changed by others in the lab network. That has to end before there is a login or an admin page: a password sent over plain HTTP is not a secret. It must hold for every installation, not only for those whose operator thought of it.

## What Changes

- **BREAKING** The image serves its pages, live connections and exports only over HTTPS, on the port it already uses (`PORT`, 4001 in the supplied compose file). Addresses change from `http://` to `https://`; the old ones show an error.
- Without a certificate of the operator, the image makes a self-signed one at the first start and keeps it over updates. Browsers warn about it until a user accepts it.
- An operator can provide a certificate and key. Renewed files are used after a reload command, without a restart, so a renewal never interrupts a recording.
- A certificate that can't be used is reported at the start, before the service connects to a node.
- `HTTPS=off` brings back plain HTTP, and logs a warning at every start.
- A port that can't be opened ends the start before a node is connected, also when it is not allowed rather than taken.
- The image build fails if the image serves a page over plain HTTP.

Out of scope:
- a login, and any restriction of who may use the service
- certificates from a certificate authority (ACME), a certificate authority of our own, and a proxy in the compose file
- HSTS, which would keep users from accepting the self-signed certificate once a browser has stored it
- a redirect from the old `http://` addresses, which would need a second port
- encryption between the service and the SECoP nodes or the database
- live pages at an address that is a literal IPv6 address (`https://[…]:4001`), which don't work over plain HTTP either
- the development server, which stays on `http://localhost:4000`

## Capabilities

### New Capabilities
- `https-serving`: how the service is reached by browsers and scripts: HTTPS only, and which certificate it uses

### Modified Capabilities
- `session-continuity`: a start also ends without harm if the port can't be opened for another reason than being taken

## Impact

- **Code**: `config/runtime.exs`, `SecantService.Application` (the recording starts after the web server), the release's `server` script.
- **Image**: `Dockerfile` declares a volume for the certificate. The image workflow gets a check of the running image.
- **Deployment**: `docker-compose.yml` and `.env.example`. An existing compose file, port mapping and firewall keep working. A proxy in front of the service has to talk HTTPS to it.
- **Users**: a certificate warning in every browser, which some browsers repeat after a while (Chrome after about a week). Settings a browser stores for the page's address, such as the theme, start from their defaults. Scripts that download exports need the new address and must accept the certificate.
- **Dependencies**: none new. `openssl` is already in the image.
- **Database**: no migration.
