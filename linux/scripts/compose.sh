#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ -z "${LINUX_HOST_ROOT:-}" ] && command -v findmnt >/dev/null 2>&1; then
  mount_target=$(findmnt -nr -o TARGET -T "$PWD" 2>/dev/null || true)
  mount_root=$(findmnt -nr -o FSROOT -T "$PWD" 2>/dev/null || true)

  if [ -n "$mount_target" ] && [ -n "$mount_root" ]; then
    export LINUX_HOST_ROOT="${mount_root}${PWD#"$mount_target"}"
  fi
fi

if [ -z "${LINUX_REPO_ROOT:-}" ]; then
  if [ -n "${LINUX_HOST_ROOT:-}" ]; then
    export LINUX_REPO_ROOT="${LINUX_HOST_ROOT}/.."
  else
    export LINUX_REPO_ROOT="$PWD/.."
  fi
fi

explicit_env_file=false
for argument in "$@"; do
  if [ "$argument" = "--env-file" ]; then
    explicit_env_file=true
    break
  fi
done

if [ "$explicit_env_file" = false ]; then
  set -a
  # shellcheck source=/dev/null
  . ./.env.example
  if [ -f .env ]; then
    # shellcheck source=/dev/null
    . ./.env
  fi
  if [ -f "$PWD/../.env.secrets" ]; then
    # shellcheck source=/dev/null
    . "$PWD/../.env.secrets"
  fi
  set +a
fi

if command -v podman-compose >/dev/null 2>&1; then
  exec podman-compose "$@"
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  exec docker compose "$@"
fi

if command -v podman >/dev/null 2>&1; then
  exec podman compose "$@"
fi

echo "No Podman Compose or Docker Compose installation found." >&2
exit 127
