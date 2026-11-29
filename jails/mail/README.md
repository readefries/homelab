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

Logins: the mailbox address (`readefries@`, `piter@`, `hannah@`, `obe@`, `geertje@xs4some.nl`)
with its password from the vault (plaintext copies in the repo's `.env.secrets`, not in git).

## How mail flows

- **Mailboxes:** `mail_mailboxes` in `host_vars/edge.yaml`: readefries, piter, hannah,
  obe, geertje, each with its aliases (and readefries with the subdomain
  `readefries.xs4some.nl`). Passwords in the vault (`mail_password_<name>`,
  readefries: `mail_user_password`). **Adding/removing an alias:** edit the list, run
  `--tags mail --limit edge`. `+labels` work on every address.
- **In:** Soverin receives (MX unchanged); every address is (or becomes) an alias of the
  readefries Soverin account. `getmail6` (cron, every 5 minutes, as `vmail`) fetches its
  INBOX and hands each message to `mail-route`, which passes it to Postfix addressed to
  the **original recipient**: the bottom-most `Delivered-To` in one of our domains
  (Soverin stacks a new one on top when it passes a message on internally). Postfix's
  `virtual` table (generated from the list) delivers it over LMTP to the mailbox(es);
  piter and hannah also go to readefries (`copy_to`), where sieve files them in
  `INBOX/bern`. Addresses that aren't listed go to readefries' `Unknown` folder
  (`readefries+unknown@`), which Dovecot empties after 30 days. Trial setting:
  `delete = false`, Soverin keeps everything; getmail's state in `/var/db/getmail` keeps
  it from delivering anything twice.
- **Out:** clients send to Postfix on 587 (TLS + Dovecot SASL). Each login may only use
  its own addresses (`sender_logins`, `reject_sender_login_mismatch`; +labels and the
  subdomain included). Mail to our own domains is delivered locally; everything else is
  relayed through `smtp.soverin.net:587` as `readefries@xs4some.nl`
  (`mail_soverin_password`). SPF/DKIM/reputation stay Soverin's. Port 25 is not open.
- **Sieve:** readefries' rules are `roles/mail/files/readefries.sieve` (Unknown,
  calendar reminders to Trash, the kids to `INBOX/bern`, everything not sent to
  `readefries@`/`hbruinsma@` directly to `INBOX/net-oan-my`); `fileinto :create` makes
  missing folders. The other mailboxes have no rules.
- **TLS:** the edge's Caddy (ingress jail) has a `mail.xs4some.nl` site only to obtain
  and renew the certificate. Its certificate store is mounted read-only at
  `/mnt/caddy-certs`; `mail-cert-sync.sh` (deploy + daily cron) copies the pair to
  `/usr/local/etc/ssl/mail/` and reloads Dovecot and Postfix when it changed.

## Files (rendered by the `mail` role)

- `/usr/local/etc/dovecot/dovecot.conf`, `users` (bcrypt hash, regenerated only when
  the vault password no longer verifies)
- `/usr/local/etc/postfix/main.cf`, `master.cf`, `sasl_passwd`, `virtual`, `vmailbox`,
  `sender_logins` (+ `.lmdb`)
- `/usr/local/libexec/mail-route` (getmail's MDA)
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
doas jexec mail postmap -q obruinsma@xs4some.nl lmdb:/usr/local/etc/postfix/virtual  # where does it go?
doas jexec mail grep orig_to= /var/log/maillog | tail     # routing per message
```

Backup: the maildirs (`/var/mail/vhosts`) by the edge's backup jail to
`filen:/backups/mail`.

## Later

- Migrate the existing mail from Soverin with `imapsync`.
- Phase B: Postfix receives on 25, MX to the edge, Rspamd (spam + DKIM signing),
  getmail goes; Soverin as relay and backup MX.
