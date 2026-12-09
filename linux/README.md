# Linux recovery spike

This directory is the Linux counterpart to `jails/`. It is deliberately local and
non-production: no existing host, DNS record, backup, router, or FreeBSD jail is
changed.

The devcontainer uses the host's rootless Podman socket at
`/var/run/user/1000/podman/podman.sock`. Rebuild the devcontainer after changing
[`.devcontainer/Dockerfile`](../.devcontainer/Dockerfile) or
[`.devcontainer/devcontainer.json`](../.devcontainer/devcontainer.json). Ensure the
host socket is enabled first:

```sh
systemctl --user enable --now podman.socket
```

The spike now prioritizes the mail recovery path:

- Mail (Dovecot, Postfix, Rspamd, getmail and Unbound)
- Caddy ingress
- Vaultwarden
- Radicale
- Pocket-ID
- Redis
- Grafana, VictoriaMetrics and Telegraf
- Syncthing with a two-way Filen mirror

Immich/Postgres, Syncthing/Filen, UniFi and monitoring remain later work. Mail is
included first because the mailbox and its restored Maildirs are the highest-priority
recovery target.

The maintained Debian deployment is managed by the `linux-edge` Ansible role:

```sh
cd jails/host-config/ansible
ansible-playbook -i inventory site.yaml --tags linux --limit edge_linux
```

The role syncs only source/configuration, renders secrets from the Ansible vault,
configures rootless Podman, WireGuard, user systemd units and fail2ban. It never
replaces runtime `data/`, `backups/` or `restore/` directories.

Verify or update the existing DNS TLSA record after Caddy installs the certificate.
The authoritative deSEC record was already verified to match this value at the
Debian cutover:

```text
_25._tcp.mail.xs4some.nl.  TLSA 3 1 1
6cb8e1c5c51ee8f0a0a4327f79e08f8a8afa4e8345351512b9f6e776b59edf31
```

## Host preparation

The repository can be copied to an eventual Linux host without knowing its final
path in advance. From the checkout on that host:

```sh
./scripts/prepare.sh
./scripts/preflight.sh
./scripts/restore-download.sh all
./scripts/restore-apply.sh all
./scripts/install-host-units.sh
loginctl enable-linger "$USER"
systemctl --user enable --now homelab-linux.service
systemctl --user enable --now homelab-linux-backup.timer
systemctl --user start homelab-linux.service
```

Run `restore-apply.sh SERVICE --dry-run` first to validate and stage one or all
archives without stopping services. A real apply keeps the previous bind-mount
directories under `restore/previous-<timestamp>/` for rollback, then runs
`verify-restore.sh` against IMAP folders, CalDAV collections and SQLite integrity.

The systemd installer creates a user service for the Compose stack and a nightly
03:00 Filen backup timer, but deliberately leaves both disabled until restored data
has passed verification. The service loads the ignored root `.env.secrets` and
`linux/.env`, so those files must be present before enabling it.

## Start

```sh
cd linux
./scripts/prepare.sh
./scripts/compose.sh config
./scripts/compose.sh up -d
./scripts/smoke-test.sh
./scripts/smoke-mail.sh
```

`prepare.sh` copies `.env.example` to the ignored `.env`. Replace every `change-me`
value before starting. When the repository's ignored `.env.secrets` exists,
`compose.sh` also loads it and uses the existing `*_MAIL_PASSWORD` and
`SOVERIN_MAIL_PASSWORD` variables. `prepare.sh` also hashes the seven
`CALDAV_*_PASSWORD` values into ignored `data/radicale-users/users`; plaintext
values are never copied into versioned files.
The example image tags are for the local spike; pin verified production images by
digest before a real migration. The devcontainer uses the host-resolvable
`host.containers.internal` name for smoke tests; set `SMOKE_HOST` when the Podman
service is reached through another host name or address.

Vaultwarden is pinned to 1.37.5 because Bitwarden browser extensions use the newer
`/identity/accounts/prelogin/password` API shape. Vaultwarden 1.35.3 returned 404 for
that endpoint and forced extension login compatibility failures.

Getmail is disabled by default so the spike cannot consume Soverin's live inbox.
Before enabling it on a restored mailbox, run
`./scripts/bootstrap-getmail-state.sh`. This reads the current Soverin INBOX UIDs
and marks only UIDs whose `Message-ID` is already present in any restored Maildir.
Then set `MAIL_FETCH_ENABLED=true`; the unmatched newer messages are fetched once.
The container exposes local test ports `${MAIL_SMTP_PORT}`, `${MAIL_IMAPS_PORT}`,
`${MAIL_SUBMISSION_PORT}` and `${MAIL_MANAGESIEVE_PORT}`; these are not published by
the real router or firewall.

The local ingress listens on `${HTTP_PORT}` and routes by host header:

```sh
curl -H 'Host: edge.localhost' http://127.0.0.1:8080/
curl -H 'Host: vaultwarden.localhost' http://127.0.0.1:8080/alive
curl -H 'Host: auth.localhost' http://127.0.0.1:8080/
```

Caddy starts independently of backend health. A stopped backend therefore returns
502 from Caddy instead of preventing ingress and every unrelated route from starting.

The services proven in the disposable hardening harness use rootless seccomp,
`no-new-privileges`, dropped capabilities, read-only root filesystems, tmpfs and
CPU/memory limits. Entry-point ownership setup retains only the capabilities each
image needs. Radicale, Redis, mail and Telegraf run the profiles proven by their
disposable checks. Mail generates configuration under `/run/mail-config`, while
its Postfix queue and Rspamd state remain persistent.

Grafana and Syncthing are LAN-only at `grafana.xs4some.nl` and
`syncthing.xs4some.nl`. Syncthing peers outside the LAN reach sync traffic at
`172.16.31.1:22000`; WireGuard client configurations must include
`172.16.31.0/24`.

`Documents` and `Music` are restored one-way from Filen before the persistent
two-way mirror is enabled. A fresh host gets a new Syncthing device ID and must be
paired with every client; existing folder contents are not used to infer that ID.

## Data layout

All application state is under the ignored `data/` directory. A future restore must
stop the target service, extract its Filen archive into the corresponding directory,
fix ownership inside the container, run integrity checks, and then start it.

The mail backup extracts to `data/mail/` with the original
`xs4some.nl/<mailbox>/Maildir` layout. Getmail deduplication state is separate under
`data/getmail/` and TLS material is generated locally under `data/mail-tls/`. Linux
mail backups include `data/getmail/` as `.getmail-state/`, and `restore-apply.sh`
restores both locations atomically.

Pocket-ID 2.19.3 stores its persistent database at `/app/data/`, despite older
Pocket-ID container examples using `/app/backend/data`. The Linux stack mounts the
restored `data/pocket-id/` volume at `/app/data` so users and WebAuthn credentials
remain visible. Pocket-ID is pinned to 2.19.3 because the restored database contains
the October 2026 schema and rejects the older 1.16 image.

Configuration is versioned under `config/`; secrets remain in `.env`, which is
ignored.

## Validation criteria

The spike is complete when:

1. every container becomes healthy, including mail's Postfix and Dovecot processes;
2. mail accepts authenticated IMAP/ManageSieve/submission connections and delivers to
   the restored Maildirs;
3. Caddy routes all three application hostnames;
4. an app can write state and restart without losing it;
5. a real Filen archive can be extracted into a stopped container volume;
6. restored mail and the lower-priority applications expose the expected state.

For Syncthing, verify both folder counts and a complete first Filen mirror cycle
before enabling device pairing. `FILEN_SYNC_ENABLED` remains false until this check
has completed.

Remove the lab without deleting the repository:

```sh
./scripts/compose.sh down
```

Use `./scripts/compose.sh down -v` only when the named Caddy volumes may be discarded.
