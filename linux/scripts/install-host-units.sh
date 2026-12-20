#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ "${XDG_RUNTIME_DIR:-}" = "/tmp/user/1000" ]; then
  echo "This installer must run directly on the Linux host, not from the devcontainer." >&2
  exit 1
fi

unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$unit_dir"

for template in systemd/*.in; do
  unit=$(basename "$template" .in)
  sed "s|@WORKDIR@|$PWD|g" "$template" >"$unit_dir/$unit"
done

systemctl --user daemon-reload

echo "Installed the backup units in $unit_dir."
echo "The containers are Quadlet units rendered by Ansible (homelab.target)."
echo "After restoring and verifying data:"
echo "  loginctl enable-linger $USER"
echo "  systemctl --user enable --now homelab-linux-backup.timer"
