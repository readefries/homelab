#!/bin/sh
# Reads syslog lines from stdin (wired via a syslogd pipe destination in
# /etc/syslog.conf) and fires an alert on genuine unexpected CARP failovers.
# We key specifically on the "master timed out" substring: it only appears
# when a peer stops responding (real failover), not during normal boot-time
# CARP initialization ("hardware interface up", "initialization complete"),
# keeping this event-driven and low-noise instead of a polled check.
set -eu

while IFS= read -r line; do
  case "$line" in
    *carp:*"master timed out"*)
      /usr/local/sbin/ntfy-alert.sh urgent "CARP failover on $(hostname)" "$line"
      ;;
  esac
done
