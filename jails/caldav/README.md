# Caldav / Radicale (FreeBSD jail)

Self-hosted CalDAV/CardDAV server, running as a Bastille jail at `172.16.3.14`.
Replaces ~7 shared Soverin calendar accounts (several only ever used for calendar
sharing, no mail) with per-person logins/collections. Radicale listens on plain HTTP
inside the jail — TLS terminates centrally at the [`ingress`](../ingress) front-door
jail, same as every other web-facing service here. Stateful (real calendar/contact
data) and pinned to a single host, same rationale as `vaultwarden`/`syncthing`;
deployed on **mnemonic**.

## Components

- **Jail**: `caldav`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages
  Radicale directly (`py312-radicale` — 15.1-RELEASE's default Python flavor is 3.12,
  not 3.11). No build-from-source. The package's OPTIONS_DEFAULT includes BCRYPT, so
  `py-bcrypt` comes along as a dependency — no separate package needed for bcrypt
  password hashing.
- **Runs as** the port's own dedicated `radicale` user/group (auto-created by the
  port at pkg-install time — it does **not** exist on the host, only inside the
  jail) on internal HTTP port **5232** (Radicale's own default).
- **Config**: [`files/config`](files/config) (static, CP'd by the Bastillefile — the
  one dynamic value, the bind address, is filled in by the Ansible role from this
  jail's own IP) and [`files/rights`](files/rights) (the per-user sharing model, see
  below).
- **Auth**: `htpasswd`-style file at `/usr/local/etc/radicale/users`, bcrypt hashes.
  **Not** CP'd by the Bastillefile like `files/config`/`files/rights` — it's rendered
  by the `caldav` Ansible role instead, generated per-deploy from `caldav_users`
  (plain usernames, `vars.yaml`) + `caldav_user_passwords` (vaulted plaintext,
  `vault.yaml`) via [`scripts/htpasswd-gen`](scripts/htpasswd-gen) (a small Go tool,
  run on the control node via `delegate_to: localhost` — avoids needing
  py-passlib/py-bcrypt installed on the FreeBSD host just for this one file).
- **Storage**: flat-file collections under `/var/db/radicale/collections/`.

## Sharing model

Radicale has no invite/auto-merge UI, so cross-user access is granted purely via
[`files/rights`](files/rights) regex rules (first match wins, evaluated top to
bottom) — not real per-collection ACLs/ownership:

- Everyone has full read/write on their own collection(s).
- readefries + elizabeth + arthur (the co-parents) have read/write on hannah's and
  piter's (the kids') calendars.
- elizabeth and arthur have read/write on each other's calendars.
- A `[root]` rule granting every authenticated user read access to `collection: ^$`
  is required for CalDAV/CardDAV client discovery (the initial `PROPFIND` against
  `/` for `current-user-principal`) — without it, discovery gets a blanket 403 from
  the `[default]` deny-all fallback before it ever reaches a per-user rule.

Once rights are granted, a person sees the shared collection in their own client only
by adding it as an **explicit second CalDAV account** pointing at the collection's
full URL (e.g. `https://caldav.xs4some.nl/hannah/calendar/`), still authenticating as
themselves — client auto-discovery only ever surfaces a user's own principal
collections. readefries's own client instead uses a live bidirectional `vdirsyncer`
mirror (host-local, not in this repo) so the kids' calendars show up automatically
without a second account.

## Users

Five users, each with their own login and principal: `readefries`, `elizabeth`,
`arthur`, `hannah`, `piter` (`caldav_users` in `vars.yaml`). Address books
(CardDAV) exist for `readefries`, `hannah`, and `piter` only (elizabeth's and
arthur's contacts were never requested/migrated).

## Migration from Soverin

One-time migration used `vdirsyncer` (host-local tooling on mnemonic, deliberately
**not** committed to this repo — transitional only) to copy 2510 calendar events + 298
contacts from 2 Soverin accounts into pre-created Radicale collections (`MKCALENDAR`/
extended `MKCOL`), avoiding vdirsyncer's auto-discovery (which would have named
collections after Soverin's raw GUID slugs, and double-imported the kids' shared
calendars into the wrong account). Verified via matching `PROPFIND` `getetag` counts
on both sides. A `*/10` host cron kept both sides in sync during the soak period;
Soverin itself is not yet decommissioned (revisit once all devices are confirmed
migrated).

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit caldav_hosts --tags bootstrap,caldav
```

## Backups

Handled by the dedicated [`backup`](../backup) jail (rclone → Filen, daily 03:00,
30-day retention) — `/var/db/radicale/collections` is nullfs-mounted read-only into
the backup jail. Also covered by the [`alerting`](../alerting) role's
dead-man's-switch heartbeat check.

## Status

**Deployed and live on mnemonic** (2026-07-26) at `172.16.3.14:5232`, fronted by the
`ingress` jail at `https://caldav.xs4some.nl` — verified end-to-end through the full
stack (`PROPFIND` with auth → HTTP 207), not just directly against the jail IP.
Migration from Soverin completed for the 5 real calendars + 3 address books listed
above; ongoing host-local sync keeps both sides consistent during the soak period.
