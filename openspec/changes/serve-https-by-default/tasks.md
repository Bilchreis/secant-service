# Tasks

## 1. HTTPS in the service

- [x] 1.1 Read `HTTPS` (`on` by default, or `off`), `SSL_CERT_PATH` and `SSL_KEY_PATH` in `config/runtime.exs`, an empty one as not set. Raise for another `HTTPS`; and, only if it is on, for a path that is not absolute. The endpoint gets `https:` on `PORT` with the log level and `num_acceptors` from design.md and `http: false`, and `url:` this port; with `HTTPS=off` it is configured as today, with the same `num_acceptors`. Remove `http:` from `config/prod.exs`. Verify with a test that evaluates the production configuration with different environments, also without a certificate as `migrate` does
- [x] 1.2 Check the certificate in `SecantService.Application` before the first child starts, if the web server is to run with HTTPS: a path not set, file missing, unreadable, unparsable or a key with a password, key of another certificate; warn about an expired one. Verify with tests on RSA and EC certificates made in the test, one with an intermediate certificate, for each scenario of "An unusable certificate is reported at the start"
- [x] 1.3 Let the check of the port end the start with the port and the reason for every error, not only for a taken port, and for the HTTPS port as well. Verify with tests for a taken port and for one that can't be opened
- [x] 1.4 Log a warning at the start with `HTTPS=off`. Verify with a test on the logged text
- [x] 1.5 Verify with a test on a server with the endpoint's settings that a plain HTTP request gets no content, and that with several connections open that have sent nothing it stops within one `shutdown_timeout`

## 2. The certificate of the image

- [x] 2.1 Add the script that makes the self-signed certificate as described in design.md, and call it from `rel/overlays/bin/server`, which still ends with `exec`. Verify with tests that run it: names (also the one with `.local`, for a host name with and without a domain), addresses and `CA:FALSE` in the certificate; mode of the key; a second run changes nothing; a leftover temporary directory does no harm; clear error for a directory that can't be written; nothing made with `HTTPS` other than `on`, or with one of the paths set
- [x] 2.2 Create `/app/tls` as `nobody` with mode 700 and then declare it as a volume in the `Dockerfile`; add the named volume to `docker-compose.yml`, and the new settings to `.env.example`. Verify with `docker compose config`, and by updating a container twice with the previous compose file: same certificate
- [x] 2.3 Add the check of the running image to `docker-build-push.yml`, before anything is published, with a TimescaleDB container and a wait until the service answers: `/dashboard` over HTTPS gets the page, and over plain HTTP no answer. Verify that it passes, and that it fails for the current release

## 3. Documentation

- [x] 3.1 README and `guides/getting-started.md`: new address and settings; the warning, what it means and that browsers repeat it; own certificate with the `openssl` command, a mount of its directory (not of the single files, as a replaced file would not be seen) with copies of the files (certbot's are links that lead out of their directory) that `nobody` can read; renewal with the reload command and the one that shows the certificate being served; HSTS of the parent domain; a proxy in front; reaching the host by its `.local` name, what it needs and where it does not work; downloading exports by script, with a name that is in the certificate or with `--connect-to` for any address. Verify with `mix docs --warnings-as-errors`, and by running each command as written
- [x] 3.2 The update section: the new address and pages that are open during the update, installations behind a proxy, the named volume, `user:`, scripts, and going back to an older version. Verify that its commands run as written, and that the text for the published release is in the PR description

## 4. Checks on the whole

- [x] 4.1 In containers with simulated nodes: update from the current release while recording, with the previous compose file. Verify that the session continues, the stop loses no reading with a browser connected and an export running (the download itself is cut), the dashboard is served over HTTPS on the same port, and live values arrive behind a proxy that talks HTTPS to the service. Then replace an own certificate by files with an old modification time and run the reload command: new connections get the new one, and the recording spans go on
- [x] 4.2 In Chrome and Firefox, over the host's name and its IPv4 address: accept the warning, then check live values and an export. Verify that no request fails and no second warning appears
- [x] 4.3 Run `mix precommit`

## Workflow follow-up

- Before the release, tell the operators of the known installations, so that they can tell their users the new address: the image is published before the release notes.
- Right after the release, add the text for the operators to the published release notes.
