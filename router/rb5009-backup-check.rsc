# Dead-man's switch for the router's own backup container: every day at 08:15 (long after
# the 01:00 UTC run) each job's heartbeat file must have been written today, otherwise an
# ntfy alert goes out. It catches everything: a failing job, a stopped container, a lost
# disk. The container also alerts on a failed job itself (with the reason in the log).
# Status: applied 2026-12-01. Replace <NTFY_TOPIC> before importing, like rb5009-netwatch.rsc
# (the topic is in the vault as ntfy_topic). Keep the job names in step with
# router/backup/jobs.conf.
#
# Header fields are comma-separated in /tool fetch: no commas in the title.
/system script
add name=backup-check policy=read,write,test dont-require-permissions=no source={
:local topic "<NTFY_TOPIC>"
:local today [/system clock get date]
:local stale ""
:foreach j in={"zigbee2mqtt";"adguard";"mosquitto"} do={
    :local fresh false
    :do {
        :local lm [/file get ("usb1/backup/status/" . $j . ".ok") last-modified]
        :if ([:pick $lm 0 10] = $today) do={ :set fresh true }
    } on-error={}
    :if (!$fresh) do={ :set stale ($stale . " " . $j) }
}
:if ([:len $stale] > 0) do={
    :log warning ("backup-check: stale:" . $stale)
    :do { /tool fetch url=("https://ntfy.sh/" . $topic) http-method=post output=none \
        http-header-field="Title: Router backup stale,Priority: urgent,Tags: rotating_light" \
        http-data=("No backup today for:" . $stale . ". Check /container print and /log print where topics~\"container\" (container backup).") } on-error={ :log warning "backup-check: ntfy send failed" }
}
}
/system scheduler
add name=backup-check start-time=08:15:00 interval=1d on-event=backup-check comment="router backup heartbeat check"
