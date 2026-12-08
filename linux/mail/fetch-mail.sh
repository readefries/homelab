#!/bin/sh
set -eu

if [ "${MAIL_FETCH_ENABLED:-false}" != "true" ]; then
  while sleep 3600; do :; done
fi

while :; do
  runuser -u vmail -- getmail --quiet --getmaildir /var/lib/getmail --rcfile getmailrc
  sleep 300
done
