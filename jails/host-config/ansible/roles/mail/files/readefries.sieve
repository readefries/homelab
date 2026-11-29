# Managed by Ansible (mail role, files/readefries.sieve); edits over ManageSieve are
# overwritten on the next run. Ported from the Soverin rules, 2026-11-29.
#
# getmail delivers everything with the envelope recipient overridden to
# readefries@xs4some.nl, so `envelope` is useless here: match headers. Delivered-To
# carries Soverin's recipient (e.g. piter@xs4some.nl, readefries+label@xs4some.nl) next
# to our own LMTP's readefries@xs4some.nl; for subdomain addresses
# (x@readefries.xs4some.nl) Soverin writes readefries@xs4some.nl, so To/Cc decide there.
require ["fileinto", "mailbox", "regex"];

# Calendar reminders (Soverin's calendar sends them; Radicale doesn't).
if header :regex "subject" "^Reminder: event.*(will start|starts at).*$" {
  fileinto "Trash";
  stop;
}

# The children: their addresses, and school (Magister).
if anyof (
  address :all :matches ["to", "cc", "delivered-to"]
    ["hannah*@xs4some.nl", "piter*@readefries.nl"],
  address :domain :is "from" "magister.net",
  address :domain :matches "from" "*.magister.net"
) {
  fileinto :create "INBOX/bern";
  stop;
}

# Everything not addressed to me directly: +labels, subdomain addresses, lists, Bcc.
if not address :all :is ["to", "cc"] ["readefries@xs4some.nl", "hbruinsma@xs4some.nl"] {
  fileinto :create "INBOX/net-oan-my";
  stop;
}
