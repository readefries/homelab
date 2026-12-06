# Managed by Ansible (mail role, files/readefries.sieve); edits over ManageSieve are
# overwritten on the next run. Ported from the Soverin rules, 2026-11-29.
#
# The envelope recipient is the mailbox (Postfix resolved the alias), so apart from
# the Unknown marker the rules match headers. Delivered-To carries Soverin's original
# recipient (e.g. piter@xs4some.nl, readefries+label@xs4some.nl); for subdomain
# addresses (x@readefries.xs4some.nl) Soverin writes readefries@xs4some.nl, so To/Cc
# decide there.
require ["fileinto", "mailbox", "regex", "envelope", "subaddress"];

# Addresses that aren't ours: Postfix's catch-all delivers them as readefries+unknown@
# (virtual.j2). Out of sight; Dovecot empties the folder (mail_unknown_expunge).
if envelope :detail :matches "to" "unknown*" {
  fileinto :create "Unknown";
  stop;
}

# Calendar reminders (Soverin's calendar sends them; Radicale doesn't).
if header :regex "subject" "^Reminder: event.*(will start|starts at).*$" {
  fileinto "Trash";
  stop;
}

# The children: their addresses, and school (Magister).
if anyof (
  address :all :matches ["to", "cc", "delivered-to"]
    ["hannah*@xs4some.nl", "piter*@xs4some.nl"],
  address :domain :is "from" "magister.net",
  address :domain :matches "from" "*.magister.net"
) {
  fileinto :create "INBOX/bern";
  stop;
}

# Mom's mail: her outlook.com account (Gaharingsma@outlook.com) is forwarded here;
# these are hers, so pass them on to her mailbox. redirect re-injects through
# Postfix, which delivers geertje@xs4some.nl locally (own domain). She has no sieve
# rules and no forwarding, so this cannot loop. Address :is is case-insensitive.
# discard after redirect: without it the implicit keep still files a copy in
# readefries' INBOX (seen 2026-12-06 with a duplicate ANWB fetch).
# A mail also addressed directly to readefries@ would be redirected too (and not
# kept here) — acceptable: it is her mail either way.
if address :is ["to", "cc"] "Gaharingsma@outlook.com" {
  redirect "geertje@xs4some.nl";
  discard;
  stop;
}

# Everything not addressed to me directly: +labels, subdomain addresses, lists, Bcc.
if not address :all :is ["to", "cc"] ["readefries@xs4some.nl", "hbruinsma@xs4some.nl"] {
  fileinto :create "INBOX/net-oan-my";
  stop;
}
