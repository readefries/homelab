#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

set -a
if [ -f .env ]; then
  # shellcheck source=/dev/null
  . ./.env
fi
if [ -f ../.env.secrets ]; then
  # shellcheck source=/dev/null
  . ../.env.secrets
fi
set +a

source=${1:?Usage: $0 /path/to/backup.unf|backup.tar.gz}
base=${UNIFI_RESTORE_URL:-https://127.0.0.1:18443}
temporary=
cookies=

cleanup() {
  [ -z "$temporary" ] || rm -rf "$temporary"
  [ -z "$cookies" ] || rm -f "$cookies"
}
trap cleanup EXIT INT TERM

case "$source" in
  *.tar.gz)
    temporary=$(mktemp -d)
    tar -xzf "$source" -C "$temporary"
    backup=$(find "$temporary" -type f -name '*.unf' |
      sort -V | tail -1)
    ;;
  *.unf)
    backup=$source
    ;;
  *)
    echo "UniFi backup must be .unf or .tar.gz" >&2
    exit 64
    ;;
esac

[ -n "${backup:-}" ] &&
  { [ -f "$backup" ] || podman unshare test -f "$backup"; } || {
  echo "No .unf backup found in $source" >&2
  exit 1
}

if [ ! -r "$backup" ]; then
  temporary=${temporary:-$(mktemp -d)}
  podman unshare cat "$backup" >"$temporary/upload.unf"
  backup="$temporary/upload.unf"
fi

cookies=$(mktemp)
login=$(
  curl -ksS -c "$cookies" \
    -H 'Content-Type: application/json' \
    --data "$(jq -n \
      --arg username "${UNIFI_ADMIN_USERNAME:?set UNIFI_ADMIN_USERNAME}" \
      --arg password "${UNIFI_ADMIN_PASSWORD:?set UNIFI_ADMIN_PASSWORD}" \
      '{username:$username,password:$password,remember:true}')" \
    "$base/api/login"
)
printf '%s' "$login" | jq -e '.meta.rc == "ok"' >/dev/null 2>&1 || {
  echo "UniFi login failed; finish first-run setup before restoring." >&2
  exit 1
}

upload=$(
  curl -ksS -b "$cookies" -c "$cookies" \
    -F "file=@$backup;type=application/octet-stream" \
    "$base/upload/backup"
)
backup_id=$(printf '%s' "$upload" | jq -er '.meta.backup_id') || {
  echo "UniFi backup upload failed." >&2
  exit 1
}
csrf=$(awk '$6=="csrf_token" {print $7}' "$cookies")

response=$(
  curl -ksS -b "$cookies" \
    -H 'Content-Type: application/json' \
    -H 'X-Requested-With: XMLHttpRequest' \
    -H "X-CSRF-Token: $csrf" \
    --data "{\"cmd\":\"restore\",\"backup_id\":\"$backup_id\"}" \
    "$base/api/s/default/cmd/backup"
)
printf '%s' "$response" | jq -e '.meta.rc == "ok"' >/dev/null 2>&1 || {
  echo "UniFi restore command failed." >&2
  exit 1
}
printf 'Restore accepted for %s (backup_id=%s).\n' \
  "$backup" "$backup_id"
