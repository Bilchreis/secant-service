# Design

## Context

See proposal.md for the motivation. What shapes the approach:

- `config/runtime.exs` configures the endpoint with `http:` on `PORT`, on all interfaces. `SecantService.Application` checks that port before it starts anything, as the endpoint starts last.
- The image runs as `nobody` on the host's network (`network_mode: host`, needed for discovery). A process without privileges can't open ports below 1024 there. Tested: binding port 443 was refused.
- Many installations only ever run `docker compose pull && docker compose up -d` and keep an old compose file.
- The recording is the main job of the service. Nothing about certificates may interrupt one that runs.

Checked with the versions in use (Bandit 1.16, Plug 1.21, Compose):

| Question | Result |
| --- | --- |
| Are replaced certificate files used without a restart? | Not reliably: every 2 minutes Erlang drops its cached copy only if the file's modification time is recent, so files moved into place later are never used. After `:ssl.clear_pem_cache()` they were used at once, also with an old modification time |
| Does a new certificate cut existing connections? | No, one opened before stayed usable |
| How long do connections that have sent nothing delay the stop of a Bandit server? | 15 s each, one after the other: 45 s for 3. With `num_acceptors: 1` they are stopped together: 5 encrypted ones delayed the stop of the image by 19.5 s in all, and no reading was lost |
| What does a plain HTTP request to the HTTPS port get? | An error, no content. Erlang logs each as a notice |
| What does `openssl req -x509` make by default? | A certificate authority (`CA:TRUE`). With `CA:FALSE` and `serverAuth`, `curl --cacert` accepts the certificate by name and by address |
| Is the session cookie marked `secure`? | Yes, Plug does that by itself for requests over HTTPS |
| Does the origin check (`check_origin: :conn`) pass behind a proxy that talks HTTPS to the service? | Yes. With `Host: lab.example` the service sees `https`, `lab.example`, port 443 |
| Does an anonymous volume declared by the image survive an update with an old compose file? | Yes for `up -d` with a new image. No for `down` and `up`; a named volume survives both |
| Who owns such a volume? | `nobody`, if the image creates the directory as that user |

## Goals / Non-Goals

**Goals:**
- An installation is encrypted after an ordinary update, without a change to its files.
- A certificate from an authority can replace the self-signed one later by setting two paths.

**Non-Goals:**
- Protection against somebody who can redirect traffic in the lab network. With a self-signed certificate a user can't tell the service from a fake. That needs a certificate the browsers trust.

## Decisions

### HTTPS in the service, not a proxy next to it
Bandit serves HTTPS with a certificate and a key file. Renewed files are used after a reload command, as with other web servers. It needs no code: `bin/secant_service rpc ':ssl.clear_pem_cache()'` makes Erlang drop its copies. A forgotten command mostly does no harm, as Erlang notices files with a recent modification time by itself. Turning the cache off (`bypass_pem_cache`) would work without a command, but changes a setting for the whole application for something that happens a few times a year. A certificate chosen by code for each connection (`sni_fun`) is not asked for when a browser opens the service by its IP address.

A proxy such as Caddy would add a second container to every installation, need a change to every compose file, and could be left out, so it could not ensure HTTPS. It remains possible in front of the service, for example to get certificates by ACME or to serve port 443.

### HTTPS on the port of today, without a redirect
The endpoint gets `https:` on `PORT` instead of `http:`, and `http: false`. With `HTTPS=off` it is configured as today, except for the number of acceptors (below) and `url:`, which then says `http://`. Firewall rules, port mappings and the protection of an installation behind a proxy stay valid, and no other program can already use the port.

Considered: HTTPS on a port of its own, and a redirect on the old one. It would keep old bookmarks working. But it needs a second server with its own rules, and the new port has to be opened in firewalls and mapped, can be taken by another program, so that nothing is recorded after an update, and can be reached past the login of a proxy. Users only have to replace `http://` by `https://`. Bandit can't serve both on one port: a plain HTTP request to the HTTPS port gets an error (tested).

Port 443 is not available to the image, see Context.

### All connections are stopped together
The endpoint gets `num_acceptors: 1`. Browsers open connections in advance and send nothing on them, and each delays a stop by up to 15 s, one after the other. With one acceptor the 15 s are the limit for all together, which leaves the readings 75 of the 90 s that a clean stop has. The plain HTTP endpoint has the same problem today, so it gets the setting too.

### The settings are environment variables
`HTTPS`, `SSL_CERT_PATH` and `SSL_KEY_PATH` are set like `PORT`: in the `.env` file next to `docker-compose.yml`, which Compose passes to the container (`env_file`). None of them is needed; without them HTTPS is on. Two places read them: the start script `bin/server`, to decide whether to make a certificate, and `config/runtime.exs`, to configure the web server.

### The certificate is made by the start script
`bin/server` makes the certificate with `openssl` before it starts the release, only if `HTTPS` is `on` or not set and neither of the two paths is, and then sets both. An empty setting counts as not set. Anything else is left to the service, which reports it. The service itself only knows certificate files, whoever made them. It is a script of its own, so it can be tested without starting the service.

- P-256 key, valid for 10 years. A shorter life protects nothing here, and an expiry would surprise a host nobody looks after.
- `CA:FALSE` and `serverAuth`: somebody may import it as trusted, and its key must then not be able to sign for other websites.
- Names: the host's name, its short name with `.local`, `localhost`, and the IPv4 addresses from `hostname -I` and `127.0.0.1`. In lab networks host names often don't resolve without the help of IT, and addresses change with DHCP. A `.local` name is found by multicast in the same network segment without either, if the host runs Avahi. It is in the certificate whether or not it does. Browsers don't care, but a script given the certificate does. The subject is a fixed text, as it can't hold a name of more than 64 characters. With `network_mode: host` the container sees the names and addresses of the host; elsewhere its own.
- Made in a temporary directory next to `/app/tls/self-signed`, which is written to disk with `sync` and then renamed to it, so neither a kill nor a power cut in between leaves half of a pair. `umask 077`.
- It is not replaced when names change: a new certificate means a new warning for everybody, and an outdated name or address makes no difference to a browser that does not trust it anyway. A script can check the certificate against `localhost` and connect to any address (tested with `curl --connect-to`). To get a new one, `/app/tls/self-signed` is removed.

### The image declares the volume
`VOLUME /app/tls`, created before that in the `Dockerfile` as `nobody` with mode 700. This keeps the certificate over updates for compose files that know nothing about it. The supplied compose file names the volume, so it also survives `docker compose down`. A bind mount would be created by Docker as root, and could not be written.

### The recording starts after the web server
The web server used to start last, after the nodes were connected. If it could not start (port taken or not allowed, certificate missing), every restart would have cut the recording again. So the process that connects to the nodes and records, `SecantService.RecordingControl`, moves out of `SecantService.NodeRuntime` to the end of the application's children. What the pages read is still started before the web server. If that fails, the application ends without having touched a node or session, and the web server's own error is in the log. The check of the port that `SecantService.Application` had is no longer needed. The order of a stop is unchanged: the web server ends before the recording.

Considered: checking the port, the certificate and the key before the first child starts. It gives better messages and also finds a key of another certificate and a damaged intermediate one, which the web server starts with. But it was 280 lines that repeat what the web server does, for files that most installations don't have. With such files the service records, no browser can connect, and the guide has a command that shows it.

Two consequences: background jobs that are due may run before a service that was started twice by mistake ends (each job still runs only once). And after a crash of the node runtime, the recording starts again with the next comparison of `RecordingControl`, up to 2 s later, as after a crash of the recording group.

`runtime.exs` refuses values it can't use: another `HTTPS` and, only if it is on, only one of the two paths, or paths that are not absolute (Plug would look for those in the directory of the release). It doesn't look at the files, as `migrate` and `check_systems` evaluate it too and need no certificate. The `http:` setting is removed from `config/prod.exs`, so there is nothing plain HTTP could fall back to.

An unusable certificate stops the service instead of falling back to a self-signed one. A fallback would keep recording, but show users a warning they learn to ignore. Such an error appears when the operator sets the paths, while an expiry appears on its own after months. An expired certificate is used, and browsers warn about it.

### Failed handshakes are not logged one by one
Browsers break off the handshake when they show the warning, and old `http://` addresses fail in it. Erlang logs each as a notice. The log level of the listener is raised to `:warning` (`thousand_island_options: [transport_options: [log_level: :warning]]`), so these don't bury the messages about nodes.

### The check of the image
After the image is built and before it is published, the workflow starts it with a TimescaleDB container and requests `/dashboard` with `curl`: over HTTPS it has to get the page, and over plain HTTP no answer. It also asks the running service that it has no listener for plain HTTP on another port. It is next to the existing check of the system definitions. The check runs on pull requests as well. Discovery scans of the runner's own network find nothing.

### Database and queries
No migration, and no change to stored data, queries or payloads. HTTPS adds encryption to exports and live updates.

## Risks / Trade-offs

- [Old `http://` addresses show an error that doesn't say why, so the service seems gone after the update. Pages that are open during the update don't connect again] → First point of the release notes and the update section: use `https://`, and open the page anew, also on wall displays. The recording is not affected.
- [A proxy that talks plain HTTP to the service fails after the update] → The update section has a part for these: if browsers open it with `https://`, let the proxy use `https://` with the same port and pass on the host name; with another scheme on the two sides the origin check refuses the live connection. It has to trust the self-signed certificate or skip its check. A proxy that only talks plain HTTP to browsers can stay as it is with `HTTPS=off`.
- [A renewal goes wrong while the service runs, for example a key only root can read: new connections fail, and Erlang logs nothing] → The recording goes on, but the service would not start again. The guide ends the steps of a renewal with a request that shows the date of the certificate being served, and fails if the key does not belong to it. It also reveals a forgotten reload.
- [Users get used to clicking warnings away] → The guide describes how to use a certificate of the institute, and that this should come before a login is used widely.
- [Browser settings such as the theme are lost, as they belong to the page's address] → Release notes.
- [After going back to an older image, a browser may refuse to replace the `secure` session cookie over plain HTTP, and live pages don't connect] → Clearing the cookies of the host helps. Described with the rollback. The same can happen with a second instance that serves plain HTTP on the same host.
- [The host's address changes: old bookmarks fail as they do today, and browsers show the warning again for the new address] → The guide describes the `.local` address, and where it does not work: across network segments, in Wi-Fi that isolates its devices, or where UDP 5353 is blocked.
- [On Docker Desktop the certificate only has the container's own names and addresses and `localhost`] → Enough for browsers. For scripts that use other names, an own certificate is needed, or a check against `localhost`.
- [`hostname` often gives only the short name, so a script that checks the certificate fails with the full one] → The guide shows how to list the names in the certificate, and to use one of them.
- [The institute's domain uses HSTS for all its subdomains, so users can't accept the certificate] → The guide describes how to recognise it. Opening the service by its address avoids it.
- [A compose file that sets another `user:` can't write the certificate, and the service doesn't start] → The message says which directory it needs. Mentioned in the update section.
- [`docker run` without a named volume leaves unnamed volumes behind] → A few kB each.

- [An old compose file has no `stop_grace_period`, so Docker kills the service after 10 s, while one idle browser connection makes a stop take 15 s: the last readings are lost] → As before this change. The update section and the release notes tell the operators to take over the line, and to stop with `-t 90` for this update.

## Migration Plan

1. The release workflow fills the notes from the titles of the pull requests. So the title says that addresses change to `https://` and that it is a breaking change, and the text for the operators is added to the published release by hand, right after it.
2. The operator updates as usual, without a change to files, ports or firewall, and tells the users the new address. The named volume should be taken over in the same step: added later, it is a new, empty volume, and means a new certificate and warning.
3. Rollback: start the previous image version. It serves plain HTTP on the same port again, and ignores the volume and the new settings.
