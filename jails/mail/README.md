# Mail (FreeBSD jail, edge VPS)

Phase A of running mail ourselves: a mailbox with server-side rules, while Soverin keeps
receiving (MX) and does the actual sending. Bastille jail `mail` on the edge VPS at
`10.20.0.30` / `fd00:20::30` (bastille0); pf on the edge publishes its ports on both
families.

| Port | What | Client setting (Thunderbird) |
|---|---|---|
| 993 | IMAPS (Dovecot) | `mail.xs4some.nl`, SSL/TLS, normal password |
| 587 | Submission (Postfix, auth via Dovecot) | `mail.xs4some.nl`, STARTTLS, normal password |
| 4190 | ManageSieve (Dovecot Pigeonhole) | the *Sieve* add-on, `mail.xs4some.nl:4190`, STARTTLS |

Login: `readefries@xs4some.nl` with `mail_user_password` (vault). The only user.

## How mail flows

- **In:** Soverin receives (MX unchanged). `readefries@xs4some.nl` is the Soverin
  catch-all. `getmail6` (cron, every 5 minutes, as `vmail`) fetches its INBOX over IMAP
  and delivers each message over **LMTP** to Dovecot, so the user's **sieve** rules run
  on delivery. Trial setting: `delete = false`, Soverin keeps everything; getmail's
  state in `/var/db/getmail` keeps it from delivering anything twice.
- **Out:** clients send to Postfix on 587 (TLS + Dovecot SASL, only logged-in users),
  which relays everything through `smtp.soverin.net:587`, logged in as
  `readefries@xs4some.nl` (`mail_soverin_password`). SPF/DKIM/reputation stay
  Soverin's. Port 25 is not open; there is no local delivery.
- **TLS:** the edge's Caddy (ingress jail) has a `mail.xs4some.nl` site only to obtain
  and renew the certificate. Its certificate store is mounted read-only at
  `/mnt/caddy-certs`; `mail-cert-sync.sh` (deploy + daily cron) copies the pair to
  `/usr/local/etc/ssl/mail/` and reloads Dovecot and Postfix when it changed.

## Files (rendered by the `mail` role)

- `/usr/local/etc/dovecot/dovecot.conf`, `users` (bcrypt hash, regenerated only when
  the vault password no longer verifies)
- `/usr/local/etc/postfix/main.cf`, `master.cf`, `sasl_passwd` (+ `.lmdb`)
- `/var/db/getmail/getmailrc` (Soverin password), `/etc/cron.d/mail`
- Maildirs: `/var/mail/vhosts/xs4some.nl/readefries/Maildir`, sieve scripts in
  `.../readefries/sieve/` (active one: `.dovecot.sieve`)
- The mail rules: `roles/mail/files/readefries.sieve` (ported from Soverin), installed
  as the active script. Change them in the repo; ManageSieve edits get overwritten.
  getmail overrides the envelope recipient, so rules match headers (To/Cc and
  Soverin's `Delivered-To`), never `envelope`. Test without delivering:
  `doas jexec -U vmail mail sieve-test /var/mail/vhosts/xs4some.nl/readefries/sieve/readefries.sieve msg.eml`

## Runbook

```sh
ssh edge.xs4some.nl
doas jexec mail tail /var/log/dovecot.log /var/log/getmail.log /var/log/maillog
doas jexec mail su -m vmail -c 'getmail --getmaildir /var/db/getmail --rcfile getmailrc'  # fetch now
doas jexec mail postqueue -p          # outgoing queue
doas jexec mail doveadm mailbox status -u readefries@xs4some.nl messages INBOX
```

Backup: the maildirs (`/var/mail/vhosts`) by the edge's backup jail to
`filen:/backups/mail`.

## Later

- Migrate the existing mail from Soverin with `imapsync`.
- Phase B: Postfix receives on 25, MX to the edge, Rspamd (spam + DKIM signing),
  getmail goes; Soverin as relay and backup MX.
