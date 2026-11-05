#!/bin/sh
# Shared helper sourced by every check-*.sh script in this role: tracks each
# check's last-known status in a small state file under /var/db/alerting/, so
# checks only alert on a state CHANGE (bad->ok or ok->bad) instead of paging
# every single time a cron run happens to see the same already-known problem.
#
# Usage (from a check script):
#   . /usr/local/sbin/alert-lib.sh
#   if some_problem; then
#     alert_if_changed mycheck bad urgent "Title" "Message"
#   else
#     alert_if_changed mycheck ok
#   fi

STATE_DIR=/var/db/alerting
mkdir -p "$STATE_DIR"

# alert_if_changed <check_name> <ok|bad> [priority] [title] [message]
alert_if_changed() {
  name=$1
  status=$2
  state_file="${STATE_DIR}/${name}.state"
  previous="none"
  [ -f "$state_file" ] && previous=$(cat "$state_file")

  if [ "$status" = "$previous" ]; then
    return 0
  fi
  # The state is only recorded once the notification has actually gone out. Writing it
  # first meant a single failed send (ntfy.sh unreachable, a link drop) lost that alert
  # for good: the next run saw "no change" and stayed silent. Now a failed send leaves
  # the old state in place, so the next cron run retries. (`|| return 0`: the callers
  # run under set -e, and a failed send must not abort the rest of their check.)
  if [ "$status" = "bad" ]; then
    priority=${3:?priority required when status=bad}
    title=${4:?title required when status=bad}
    message=${5:?message required when status=bad}
    /usr/local/sbin/ntfy-alert.sh "$priority" "$title" "$message" || return 0
  elif [ "$previous" != "none" ]; then
    # Only announce recovery if we'd previously alerted on a real problem —
    # not on the very first run of a check.
    /usr/local/sbin/ntfy-alert.sh default "Recovered: $name" "$name is back to normal on $(hostname)." || return 0
  fi
  echo "$status" >"$state_file"
}
