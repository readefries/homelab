#!/bin/sh
# Wrapper exec'd by the filen-sync rc.d service (runs as the unprivileged `syncthing`
# user, alongside the Syncthing daemon itself — see Bastillefile). Sources the
# vault-rendered credentials env file (written by the `syncthing` Ansible role) and
# execs `filen sync --continuous`, which keeps this jail's synced folders (Documents, Music) mirrored
# bidirectionally with Filen (Filen is the permanent archive; this jail's Syncthing
# folder is just how phone/laptop reach it live — see README.md).
#
# FILEN_CLI_DATA_DIR points at a directory that lives alongside the synced data
# itself (not under a synced folder, so it never gets synced as content) and persists
# across jail restarts — unlike the old k8s CronJob, whose equivalent state dir was
# an ephemeral emptyDir wiped every run, forcing a "cold" resync every 15 minutes.
set -eu

export PATH="/usr/local/bin:/usr/local/sbin:${PATH}"

# rc.d's su -m doesn't set HOME for the target user (it stays "/", root's home,
# which the syncthing user can't write to) — filen-cli and its node-keyring shim
# both fall back to $HOME for their own config/state files, so point it at this
# jail's persistent, syncthing-owned data dir instead.
export HOME=/usr/local/syncthing-data
export FILEN_KEYRING_SHIM_FILE=/usr/local/syncthing-data/.filen-cli-state/keyring-shim.json

. /usr/local/etc/filen-sync.env
export FILEN_EMAIL FILEN_PASSWORD
export FILEN_CLI_DATA_DIR=/usr/local/syncthing-data/.filen-cli-state

exec /usr/local/bin/filen sync --continuous
