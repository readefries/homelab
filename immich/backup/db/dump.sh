#!/usr/bin/env bash
set -euo pipefail

ALERT_WEBHOOK=${ALERT_WEBHOOK:-}
ALERT_TOKEN=${ALERT_TOKEN:-}
FILEN_DEST=${FILEN_DEST:-/backups/immich/db}
RETENTION_DAYS=${RETENTION_DAYS:-30}

: ${DB_HOSTNAME:?DB_HOSTNAME must be set}
: ${DB_PORT:=5432}
: ${DB_NAME:?DB_NAME must be set}
: ${DB_USERNAME:?DB_USERNAME must be set}
: ${PGPASSWORD:?PGPASSWORD must be set}
: ${FILEN_EMAIL:?FILEN_EMAIL must be set}
: ${FILEN_PASSWORD:?FILEN_PASSWORD must be set}

export PGPASSWORD

alert_fail() {
  local msg="$1"
  if [ -n "${ALERT_WEBHOOK}" ]; then
    payload=$(jq -n --arg title "Immich DB backup failed" --arg msg "$msg" '{title:$title,message:$msg,priority:8}')
    if [ -n "${ALERT_TOKEN}" ]; then
      curl -sS -X POST -H "Content-Type: application/json" "${ALERT_WEBHOOK}?token=${ALERT_TOKEN}" -d "${payload}" || true
    else
      curl -sS -X POST -H "Content-Type: application/json" -d "${payload}" "${ALERT_WEBHOOK}" || true
    fi
  fi
}

on_err() {
  rc=$?
  alert_fail "pg_dump backup failed with exit code ${rc} (db: ${DB_NAME}@${DB_HOSTNAME})"
  exit ${rc}
}
trap 'on_err' ERR

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
DUMP_FILE="/tmp/immich-db-${TIMESTAMP}.sql.gz"

echo "Dumping database ${DB_NAME} from ${DB_HOSTNAME}:${DB_PORT}"
pg_dump -h "${DB_HOSTNAME}" -p "${DB_PORT}" -U "${DB_USERNAME}" "${DB_NAME}" | gzip > "${DUMP_FILE}"

echo "Upload to Filen: ${FILEN_DEST}"
filen mkdir "${FILEN_DEST}" 2>/dev/null || true
filen upload "${DUMP_FILE}" "${FILEN_DEST}/$(basename "${DUMP_FILE}")"

rm -f "${DUMP_FILE}"
echo "Upload complete"

# Prune old backups
if [ "${RETENTION_DAYS}" -gt 0 ]; then
  echo "Pruning DB backups older than ${RETENTION_DAYS} days"
  json_output=$(filen list "${FILEN_DEST}" --json 2>&1 || true)
  if [ -n "${json_output}" ]; then
    files_to_delete=$(printf '%s\n' "${json_output}" | python3 /app/checkdates.py "${RETENTION_DAYS}" "${FILEN_DEST}" 2>/dev/null || true)
    if [ -n "${files_to_delete}" ]; then
      echo "${files_to_delete}" | while read -r cloudpath; do
        [ -z "${cloudpath}" ] && continue
        echo "Pruning: ${cloudpath}"
        filen rm "${cloudpath}" || echo "Failed to delete: ${cloudpath}"
      done
    else
      echo "No files to prune"
    fi
  fi
fi

echo "DB backup complete"
