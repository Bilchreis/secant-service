#!/usr/bin/env bash
# Starts an image of the service with its default settings, next to a database,
# and checks that it serves its pages over HTTPS and nothing over plain HTTP.
#
#   check_image_https.sh <image>
set -euo pipefail

image=${1:?usage: $0 <image>}
name=secant-image-check-$$
port=4001
# the same database image as an installation has
db_image=$(sed -n 's/^ *image: \(timescale\/.*\)$/\1/p' "$(dirname "$0")/../../docker-compose.yml")

cleanup() {
  docker rm --force --volumes "$name" "$name-db" >/dev/null 2>&1 || true
  docker network rm "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "::error::$1"
  docker logs --tail 50 "$name" || true
  exit 1
}

docker network create "$name" >/dev/null
docker run --detach --name "$name-db" --network "$name" --env POSTGRES_PASSWORD=check \
  "$db_image" >/dev/null

# Over TCP: while the database is set up, it only listens on its socket.
for _ in $(seq 60); do
  docker exec "$name-db" pg_isready --quiet --host "$name-db" && break
  sleep 1
done

docker run --detach --name "$name" --network "$name" --publish "127.0.0.1::$port" \
  --env PORT=$port \
  --env DATABASE_URL="ecto://postgres:check@$name-db/postgres" \
  --env SECRET_KEY_BASE="$(openssl rand -hex 32)" \
  --env TOKEN_SIGNING_SECRET="$(openssl rand -hex 32)" \
  "$image" >/dev/null

address=$(docker port "$name" $port/tcp)

# Until it answers anything, in either protocol, so an image that serves plain
# HTTP is reported at once as what it is.
for _ in $(seq 90); do
  [ "$(docker inspect --format '{{.State.Running}}' "$name")" = true ] ||
    fail "The service has ended."
  https=$(curl --silent --fail --insecure --max-time 10 "https://$address/dashboard") || https=
  # with the headers, as an answer without a body is one too
  http=$(curl --silent --include --max-time 10 "http://$address/dashboard" || true)
  [ -z "$https$http" ] || break
  sleep 1
done

[ -z "$http" ] || fail "The image answers over plain HTTP: ${http:0:200}"
[[ $https == *"<html"*"/assets/"* ]] || fail "The dashboard is not served over HTTPS: ${https:0:200}"

# on no other port either
listener=$(docker exec "$name" /app/bin/secant_service rpc \
  'IO.inspect(SecantServiceWeb.Endpoint.config(:http), label: "plain HTTP")' 2>/dev/null) || listener=
[[ $listener == *"plain HTTP: false"* ]] || fail "The image has a listener for plain HTTP: $listener"
echo "The dashboard is served over HTTPS, and nothing over plain HTTP."
