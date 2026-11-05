#!/bin/sh
# Telegraf exec input (host-metrics role): the alerting role's shell checks, as metrics.
# Each check keeps its last status in /var/db/alerting/<check>.state ("ok" or "bad");
# this turns them into alert_check,check=<name> ok=1|0 so the Homelab dashboard can show
# them. Alerting itself stays in the shell checks — they work even when the metrics jail
# is down, which a Grafana alert cannot.
for f in /var/db/alerting/*.state; do
	[ -f "$f" ] || continue
	name=$(basename "$f" .state)
	# Skip orphans: a retired check (e.g. authdns) leaves its state file behind.
	/usr/bin/grep -q "check-${name}.sh" /etc/crontab || continue
	[ "$(cat "$f")" = "ok" ] && v=1 || v=0
	printf 'alert_check,check=%s ok=%si\n' "$name" "$v"
done
