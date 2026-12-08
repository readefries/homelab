#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

./scripts/compose.sh --env-file .env.example config >/dev/null
