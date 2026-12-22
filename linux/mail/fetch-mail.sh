#!/bin/sh
set -eu

if [ "${MAIL_FETCH_ENABLED:-false}" != "true" ]; then
  while sleep 3600; do :; done
fi

# Let Rspamd come up first (a cold start compiles its patterns, ~15 s), or the first
# batch is delivered unscanned. Bounded: mail still arrives if it never does.
tries=0
until rspamc -h 127.0.0.1:11334 -t 2 stat >/dev/null 2>&1 || [ "$tries" -ge 30 ]; do
  tries=$((tries + 1))
  sleep 2
done

while :; do
  # Hourly; mail-route reads it. A failure keeps the previous list.
  if [ -z "$(find /var/lib/getmail/known-senders.json -mmin -60 2>/dev/null)" ]; then
    runuser -u vmail -- /usr/local/libexec/known-senders || true
  fi
  runuser -u vmail -- getmail --quiet --getmaildir /var/lib/getmail --rcfile getmailrc
  sleep 300
done
