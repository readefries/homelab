# Caldav / Radicale (FreeBSD jail)

> Historical Bastille implementation. Production Radicale now runs in the Linux
> stack; use [`linux/README.md`](../../linux/README.md) for its deployment model.
> Its `.ics` feeds, Soverin relays and HomeCtrl feed run in the Linux `vdirsyncer`
> container with persisted, backed-up reconciliation state.

Self-hosted CalDAV/CardDAV server, running as a Bastille jail at `172.16.3.14`.
Replaces ~7 shared Soverin calendar accounts (several only ever used for calendar
sharing, no mail) with per-person logins/collections. Radicale listens on plain HTTP
inside the jail — TLS terminates centrally at the [`ingress`](../ingress) front-door
jail, same as every other web-facing service here. Stateful (real calendar/contact
data) and pinned to a single host, same rationale as `vaultwarden`/`syncthing`.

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

Rights alone don't make a collection show up in a client: auto-discovery only lists
the collections in a user's own tree. Two ways around that:

- **Map shares** (Radicale 3.9's `[sharing]`, enabled in [`files/config`](files/config)):
  the collection appears inside the recipient's tree as a virtual collection, so normal
  discovery finds it. Same data, not a copy. The shares are `caldav_calendar_shares` in
  `vars.yaml`, rendered by the caldav role into
  `/var/db/radicale/collections/collection-db/sharing.csv` (inside the backed-up
  storage). Today: hannah's and piter's calendars for readefries, elizabeth and
  arthur (`/<user>/hannah-shared/`, `/<user>/piter-shared/`), arthur's for elizabeth
  (`/elizabeth/arthur-shared/`) and elizabeth's for arthur
  (`/arthur/elizabeth-shared/`), all read/write. The owner is always the collection's
  owner, not the recipient: Radicale's web UI hides shares the viewer owns. A share never grants more than `rights` does, users
  can't create shares themselves, and deleting a shared collection as the recipient is
  refused (403). Tested with [`scripts/sharing-test.sh`](scripts/sharing-test.sh).
- **An explicit second CalDAV account** pointing at the collection's full URL (e.g.
  `https://caldav.xs4some.nl/hannah/calendar/`), still authenticating as themselves.
  Not needed for anything covered by a share.

The shares replace an older `vdirsyncer` mirror (host-local, not in this repo) of the
kids' calendars into `readefries/hannah` and `readefries/piter`; see `jails/TODO.md`.

## Feeds

Two public `.ics` feeds are pulled into readefries's collections, so they show up on
every device without subscribing per client: Dutch holidays (`/readefries/holidays/`)
and the Breda trash collection days (`/readefries/trash/`). `vdirsyncer` in this jail
does it (`caldav_feeds` in `vars.yaml`; config `/usr/local/etc/vdirsyncer/config`,
status `/var/db/vdirsyncer/status/`, both rendered/created by the caldav role). Cron
runs it hourly at :23 (`/etc/cron.d/vdirsyncer`), one-way with the feed winning:
events removed from the feed are deleted. Only warnings and errors are logged, in
`/var/log/vdirsyncer.log`; a failed fetch just retries the next hour.

```sh
jexec caldav vdirsyncer -c /usr/local/etc/vdirsyncer/config sync   # run by hand
jexec caldav tail /var/log/vdirsyncer.log
```

To add a feed: create the collection (as its owner, MKCALENDAR or the web UI), then
add it to `caldav_feeds` and run `--tags caldav`.

A third feed — the AGOU HomeCtrl bouwagenda (`/readefries/bouw/`, the construction
schedule for bouwnummer A06, project Heiveldhoef/Tilburgseweg, Breda) — sits behind
the portal's ASP.NET form login (no HTTP basic auth), so vdirsyncer can't fetch it.
`files/hoomctrl-feed.py` (in the jail as `/usr/local/bin/hoomctrl-feed.py`) does the
whole chain — antiforgery-token form POST on the portal's `/Net` app, then the
one-time token handoff to its `/Portals` app — and syncs the events into Radicale
itself: one-way, feed wins, hourly at :41 (`/etc/cron.d/hoomctrl-feed`), errors in
`/var/log/hoomctrl-feed.log`. Credentials: `hoomctrl_username` (`vars.yaml`) +
`hoomctrl_password` (vault), rendered into `/usr/local/etc/hoomctrl-feed.env`.

```sh
jexec caldav sh -c 'set -a; . /usr/local/etc/hoomctrl-feed.env; set +a; /usr/local/bin/hoomctrl-feed.py'  # run by hand
jexec caldav tail /var/log/hoomctrl-feed.log
```

## Soverin relay (temporary)

Elizabeth's phone still syncs only with her Soverin account, and the kids' Soverin
accounts are gone, so her shared copies of their calendars went stale. Until her phone
moves to Radicale, `vdirsyncer` in this jail relays `/hannah/calendar/` and
`/piter/calendar/` two-way (every 10 minutes, Radicale wins conflicts) into new,
empty "Hannah" and "Piter" calendars in her Soverin account, and her own
`/elizabeth/personal/` with her existing Soverin calendar, so Radicale already holds
her data when her phone is switched. Her phone discovers the new calendars by itself (`caldav_soverin_relays` in `vars.yaml`, credentials in
`caldav_soverin_accounts` in the vault). Her Soverin account also still lists the
leftover shares with the same names; the relay pins the id of the new calendar, so
check ids by event count before changing it.

To retire it: set up her phone with a Radicale account, empty `caldav_soverin_relays`,
run `--tags caldav`, remove the vault entry, delete the Soverin account.

## Users

Seven users, each with their own login and principal: `readefries`, `elizabeth`,
`arthur`, `hannah`, `piter`, `obe` and `geertje` (readefries's parents;
`caldav_users` in `vars.yaml`). Address books
(CardDAV) exist for `readefries`, `hannah`, and `piter` only (elizabeth's and
arthur's contacts were never requested/migrated).

## Migration from Soverin

One-time migration used `vdirsyncer` (host-local tooling on mnemonic, deliberately
**not** committed to this repo — transitional only) to copy 2510 calendar events + 298
contacts from 2 Soverin accounts into pre-created Radicale collections (`MKCALENDAR`/
extended `MKCOL`), avoiding vdirsyncer's auto-discovery (which would have named
collections after Soverin's raw GUID slugs, and double-imported the kids' shared
calendars into the wrong account). Verified via matching `PROPFIND` `getetag` counts

The parents' calendars moved the same way on 2026-12, one-time from Soverin
(`obe@xs4some.nl` and `geertje@xs4some.nl`) with a
temporary vdirsyncer config inside this jail (rendered by hand from a throwaway
playbook, credentials included, deleted right after the run — nothing committed).
Obe's calendar (1381 events, displayname kept as "My Calendar") is now
`/obe/calendar/`; Geertje's was empty and is `/geertje/calendar/` ("Mijn kalender").
Verified by item count against Soverin before deleting the config.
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

**Historical mnemonic deployment** (2026-07-26) at `172.16.3.14:5232`, fronted by the
`ingress` jail at `https://caldav.xs4some.nl` — verified end-to-end through the full
stack (`PROPFIND` with auth → HTTP 207), not just directly against the jail IP.
Migration from Soverin completed for the 5 real calendars + 3 address books listed
above; ongoing host-local sync keeps both sides consistent during the soak period.
