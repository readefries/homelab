#!/bin/sh
# Telegraf exec input (host-metrics role): CPU temperatures in Influx line protocol.
# amdtemp(4) exposes dev.cpu.N.temperature ("45.2C") on most AMD CPUs, and also
# dev.amdtemp.N.coreM.sensorK on some. Emits whichever exists; nothing if neither.
/sbin/sysctl -e dev.cpu 2>/dev/null | /usr/bin/awk -F'=' '
	$1 ~ /\.temperature$/ {
		split($1, p, "."); v = $2; sub(/C$/, "", v)
		printf "cpu_temp,cpu=%s celsius=%s\n", p[3], v
	}'
/sbin/sysctl -e dev.amdtemp 2>/dev/null | /usr/bin/awk -F'=' '
	$1 ~ /\.sensor[0-9]+$/ {
		split($1, p, "."); v = $2; sub(/C$/, "", v)
		printf "amdtemp,sensor=%s.%s celsius=%s\n", p[4], p[5], v
	}'
