#!/usr/bin/env bash
set -euo pipefail

ALERT_WEBHOOK=${ALERT_WEBHOOK:-}
ALERT_TOKEN=${ALERT_TOKEN:-}
SOURCE_DIR=${SOURCE_DIR:-/data}
FILEN_DEST=${FILEN_DEST:-backups/immich/library}

alert_fail() {
  local msg="$1"
  if [ -n "${ALERT_WEBHOOK}" ]; then
    payload=$(jq -n --arg title "Immich library sync failed" --arg msg "$msg" '{title:$title,message:$msg,priority:8}')
    if [ -n "${ALERT_TOKEN}" ]; then
      curl -sS -X POST -H "Content-Type: application/json" "${ALERT_WEBHOOK}?token=${ALERT_TOKEN}" -d "${payload}" || true
    else
      curl -sS -X POST -H "Content-Type: application/json" -d "${payload}" "${ALERT_WEBHOOK}" || true
    fi
  fi
}

on_err() {
  rc=$?
  alert_fail "rclone sync failed with exit code ${rc} (source: ${SOURCE_DIR}, dest: filen:${FILEN_DEST})"
  exit ${rc}
}
trap 'on_err' ERR

: ${FILEN_EMAIL:?FILEN_EMAIL must be set}
: ${FILEN_PASSWORD:?FILEN_PASSWORD must be set}

# rclone requires its own password obfuscation — do it at runtime from the plain secret
export RCLONE_CONFIG_FILEN_TYPE=filen
export RCLONE_CONFIG_FILEN_EMAIL="${FILEN_EMAIL}"
export RCLONE_CONFIG_FILEN_PASSWORD="$(rclone obscure "${FILEN_PASSWORD}")"

echo "Starting rclone sync: ${SOURCE_DIR} -> filen:${FILEN_DEST}"
rclone sync "${SOURCE_DIR}" "filen:${FILEN_DEST}" \
  --progress \
  --transfers 4 \
  --checkers 8 \
  --log-level INFO

echo "Library sync complete"
