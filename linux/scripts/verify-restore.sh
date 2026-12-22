#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

service_list=${1:-all}
case "$service_list" in
  all) services="mail caldav pocket_id vaultwarden metrics_grafana metrics_vm unifi immich" ;;
  mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi|immich) services=$service_list ;;
  *) echo "Usage: $0 [all|mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi|immich]" >&2; exit 64 ;;
esac

mail_container=mail

verify_mail() {
  state_files=$(find data/getmail -maxdepth 1 -type f -name 'oldmail-*' \
    -size +0c 2>/dev/null | wc -l | tr -d ' ')
  if [ "$state_files" -eq 0 ]; then
    echo "mail: no persisted getmail deduplication state found" >&2
    exit 1
  fi

  for user in readefries piter hannah obe geertje; do
    count=$(podman exec "$mail_container" doveadm mailbox list \
      -u "$user@xs4some.nl" | awk 'NF { count += 1 } END { print count + 0 }')
    if [ "$count" -eq 0 ]; then
      echo "mail: $user has no restored IMAP folders" >&2
      exit 1
    fi
    printf 'mail: %-9s %s IMAP folders\n' "$user" "$count"
  done
  echo "mail: getmail deduplication state present"
}

verify_caldav() {
  files=$(podman exec --user radicale radicale \
    find /data/collections -type f | wc -l | tr -d ' ')
  if [ "$files" -eq 0 ]; then
    echo "caldav: no restored collection files found" >&2
    exit 1
  fi
  podman exec --user radicale radicale \
    test -f /data/collections/collection-db/sharing.csv
  health=$(podman inspect vdirsyncer --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}')
  [ "$health" = healthy ] || {
    echo "caldav: vdirsyncer is $health" >&2
    exit 1
  }
  for pair in hannah_via_elizabeth piter_via_elizabeth elizabeth_personal \
    readefries_holidays readefries_trash; do
    podman exec vdirsyncer test -s "/state/$pair.items"
  done
  echo "caldav: $files restored files"
  echo "caldav: vdirsyncer state and worker healthy"
}

verify_sqlite() {
  service=$1
  relative=$2
  database=$3
  host_source="$LINUX_HOST_ROOT/$relative"

  podman run --rm \
    --volume "$host_source:/restore-check:ro,z" \
    --entrypoint python3 \
    localhost/homelab-mail:latest \
    -c "
import sqlite3
db = sqlite3.connect('file:/restore-check/$database?mode=ro&immutable=1', uri=True)
result = db.execute('PRAGMA integrity_check').fetchone()[0]
if result != 'ok':
    raise SystemExit(result)
print('$service: SQLite integrity ok')
"
}

verify_immich() {
  immich_data=/srv/data2/homelab/immich/data
  health=$(podman inspect immich-server --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}')
  [ "$health" = healthy ] || [ "$health" = running ] || {
    echo "immich: server is $health" >&2
    exit 1
  }
  pg=$(podman inspect immich-postgres --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}')
  [ "$pg" = healthy ] || [ "$pg" = running ] || {
    echo "immich: postgres is $pg" >&2
    exit 1
  }
  originals=$(find "$immich_data/library" -type f \
    ! -name '*.xmp' 2>/dev/null | wc -l | tr -d ' ')
  [ "$originals" -gt 0 ] || {
    echo "immich: no restored original assets under $immich_data/library" >&2
    exit 1
  }
  dumps=$(find "$immich_data/backups" -maxdepth 1 -name '*.sql.gz' -size +0c 2>/dev/null \
    | wc -l | tr -d ' ')
  [ "$dumps" -gt 0 ] || {
    echo "immich: no database dump under $immich_data/backups (run Immich's backup job once first)" >&2
    exit 1
  }
  # The API must answer and the DB must be reachable through it.
  curl --fail --silent http://127.0.0.1:2283/api/server/ping | grep -q pong
  echo "immich: $originals original assets, $dumps db dump(s), API ping ok"
}

verify_unifi() {
  health=$(podman inspect unifi --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}')
  [ "$health" = healthy ] || {
    echo "unifi: controller is $health" >&2
    exit 1
  }
  counts=$(podman exec unifi-db sh -ec \
    'mongosh --quiet -u "$MONGO_USER" -p "$MONGO_PASS" \
      --authenticationDatabase "$MONGO_AUTHSOURCE" "$MONGO_DBNAME" \
      --eval "JSON.stringify({sites:db.site.countDocuments(),devices:db.device.countDocuments(),wlans:db.wlanconf.countDocuments()})"')
  printf '%s' "$counts" | jq -e \
    '.sites > 0 and .devices > 0 and .wlans > 0' >/dev/null
  backups=$(podman exec unifi \
    find /usr/lib/unifi/data/backup/autobackup -maxdepth 1 -type f \
      -name '*.unf' | wc -l | tr -d ' ')
  [ "$backups" -gt 0 ] || {
    echo "unifi: no .unf autobackup found" >&2
    exit 1
  }
  echo "unifi: $counts, $backups autobackups"
}

if [ -z "${LINUX_HOST_ROOT:-}" ]; then
  mount_target=$(findmnt -nr -o TARGET -T "$PWD")
  mount_root=$(findmnt -nr -o FSROOT -T "$PWD")
  LINUX_HOST_ROOT="${mount_root}${PWD#"$mount_target"}"
fi

for service in $services; do
  case "$service" in
    mail) verify_mail ;;
    caldav) verify_caldav ;;
    pocket_id) verify_sqlite pocket_id data/pocket-id pocket-id.db ;;
    vaultwarden) verify_sqlite vaultwarden data/vaultwarden db.sqlite3 ;;
    metrics_grafana) verify_sqlite metrics_grafana data/grafana grafana.db ;;
    metrics_vm)
      test -d data/victoria-metrics/data &&
        test ! -L data/victoria-metrics/data/indexdb &&
        test -d data/victoria-metrics/metadata
      echo "metrics_vm: restored VictoriaMetrics snapshot"
      ;;
    unifi) verify_unifi ;;
    immich) verify_immich ;;
  esac
done

echo "Restored application state verified."
