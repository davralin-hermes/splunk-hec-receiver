#!/usr/bin/env bash
# Run black-box checks against a built receiver container image.
set -euo pipefail

image="${1:-splunk-hec-receiver:local}"
port="${HEC_TEST_PORT:-18088}"
base_url="http://127.0.0.1:${port}"
tmpdir="$(mktemp -d)"
container_id=""

cleanup() {
  if [[ -n "$container_id" ]]; then
    docker logs "$container_id" || true
    docker stop "$container_id" || true
  fi
  rm -rf "$tmpdir"
}
trap cleanup EXIT

status_code() {
  curl --silent --show-error --output "$tmpdir/response" --write-out '%{http_code}' "$@"
}

container_id="$(docker run --rm --detach \
  --publish "127.0.0.1:${port}:8088" \
  --env HEC_ACCEPTED_TOKENS=smoke-token \
  "$image")"

for attempt in $(seq 1 20); do
  if curl --fail --silent --show-error --output /dev/null "$base_url/healthz"; then
    break
  fi
  if [[ "$attempt" == 20 ]]; then
    echo "receiver did not become ready" >&2
    exit 1
  fi
  sleep 1
done

[[ "$(status_code --request POST --data '{}' "$base_url/services/collector/event")" == 401 ]]
grep --fixed-strings '"code":4' "$tmpdir/response"

[[ "$(status_code \
  --header 'Authorization: Splunk smoke-token' \
  --header '__splunk_app_name: ci-smoke' \
  --data-binary '{"event":"plain smoke"}' \
  "$base_url/services/collector/event")" == 200 ]]
grep --fixed-strings '"code":0' "$tmpdir/response"

printf '{"event":"gzip smoke"}\n' | gzip --stdout > "$tmpdir/events.gz"
[[ "$(status_code \
  --header 'Authorization: Splunk smoke-token' \
  --header 'Content-Encoding: gzip' \
  --data-binary "@$tmpdir/events.gz" \
  "$base_url/services/collector")" == 200 ]]

curl --fail --silent --show-error "$base_url/api/v1/events" > "$tmpdir/events.json"
grep --fixed-strings '"event":"plain smoke"' "$tmpdir/events.json"
grep --fixed-strings '"event":"gzip smoke"' "$tmpdir/events.json"
grep --fixed-strings '"app_name":"ci-smoke"' "$tmpdir/events.json"

docker exec "$container_id" /splunk-hec-receiver healthcheck
