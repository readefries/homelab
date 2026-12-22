#!/bin/sh
# Called by Dovecot (IMAPSieve) with a message on stdin when it is moved into or
# out of Junk. Never fails: a refused learn (already learned, too short) or a
# stopped Rspamd must not disturb the move itself.
case "${1:-}" in
  spam|ham) ;;
  *) echo "Usage: $0 spam|ham" >&2; exit 64 ;;
esac

/usr/bin/rspamc -h 127.0.0.1:11334 -t 20 "learn_$1" >/dev/null 2>&1 || true
