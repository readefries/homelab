#!/usr/bin/env bash

set -euo pipefail

if ! command -v claude >/dev/null 2>&1; then
    sudo npm install -g @anthropic-ai/claude-code
fi

workspace_folder="${containerWorkspaceFolder:-/workspaces/homelab}"

printf 'use-keyboxd\n' >"$HOME/.gnupg/common.conf"
chmod 0600 "$HOME/.gnupg/common.conf"

if ! git config --global --get-all safe.directory | grep -Fxq "$workspace_folder"; then
    git config --global --add safe.directory "$workspace_folder"
fi
# Ansible collections aren't part of ansible-core (pipx, Dockerfile) — without these the
# playbook fails at parse time ("couldn't resolve module/action ansible.posix.*").
ansible-galaxy collection install -r "$workspace_folder/ansible/requirements.yml"
