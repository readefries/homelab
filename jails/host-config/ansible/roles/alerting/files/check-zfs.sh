#!/bin/sh
# Alerts on unhealthy ZFS pools or pools nearing capacity — a full pool takes down
# every jail on that host, not just one service, so this is worth paging on.
set -eu
. /usr/local/sbin/alert-lib.sh

CAPACITY_THRESHOLD=85 # percent

bad=0
details=""

# zpool status: anything other than ONLINE for the pool itself is worth knowing.
while read -r pool health; do
  [ -z "$pool" ] && continue
  if [ "$health" != "ONLINE" ]; then
    bad=1
    details="${details}${pool}: ${health}\n"
  fi
done <<EOF
$(zpool list -H -o name,health)
EOF

# Capacity: zpool list's CAP column, strip the trailing %.
while read -r pool cap; do
  [ -z "$pool" ] && continue
  cap_num=${cap%\%}
  if [ "$cap_num" -ge "$CAPACITY_THRESHOLD" ]; then
    bad=1
    details="${details}${pool}: ${cap} full\n"
  fi
done <<EOF
$(zpool list -H -o name,capacity)
EOF

if [ "$bad" -eq 1 ]; then
  alert_if_changed zfs bad high "ZFS problem on $(hostname)" "$(printf '%b' "$details")"
else
  alert_if_changed zfs ok
fi
