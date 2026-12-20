#!/bin/sh
# Print the security- and wiring-relevant settings of containers in a stable,
# diffable form. Used during the Compose -> Quadlet migration: capture before,
# capture after, diff. Environment variables are listed by name only.
#
#   ./scripts/inspect-hardening.sh grafana telegraf > /tmp/before.txt
set -eu

if [ "$#" -eq 0 ]; then
  echo "Usage: $0 CONTAINER..." >&2
  exit 64
fi

for name in "$@"; do
  podman inspect "$name" | jq -r --arg name "$name" '.[0] as $c | [
    "== \($name)",
    "user: \($c.Config.User // "")",
    "entrypoint: \($c.Config.Entrypoint // [] | if type == "array" then join(" ") else . end)",
    "cmd: \($c.Config.Cmd // [] | join(" ") | gsub("AuthKey=[^ ]+"; "AuthKey=<redacted>"))",
    "read_only: \($c.HostConfig.ReadonlyRootfs)",
    "security_opt: \($c.HostConfig.SecurityOpt // [] | sort | join(","))",
    "caps: \($c.EffectiveCaps // [] | sort | join(","))",
    "memory: \($c.HostConfig.Memory)",
    "nano_cpus: \($c.HostConfig.NanoCpus)",
    "network_mode: \($c.HostConfig.NetworkMode | sub("^bridge$"; "bridge") )",
    "networks: \($c.NetworkSettings.Networks // {} | keys | join(","))",
    "tmpfs: \($c.HostConfig.Tmpfs // {} | keys | sort | join(","))",
    "ports: \($c.HostConfig.PortBindings // {} | to_entries | map("\(.value[0].HostIp // ""):\(.value[0].HostPort)->\(.key)") | sort | join(","))",
    "mounts:", ($c.Mounts | map("  \(.Name // .Source) -> \(.Destination) rw=\(.RW)") | sort | .[]),
    "env_names: \($c.Config.Env | map(split("=")[0]) | sort | unique | join(","))",
    "healthcheck: \($c.Config.Healthcheck.Test // [] | join(" "))"
  ] | .[]'
done
