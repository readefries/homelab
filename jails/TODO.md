TODO:
- Elizabeth's phone to Radicale (2026-11-29): until then the caldav jail on the edge relays
  hannah's, piter's and her own calendar two-way with her Soverin account
  (`caldav_soverin_relays`, jails/caldav/README.md "Soverin relay"). Then drop the relays
  and her Soverin account (license fee). The old Soverin<->Radicale cron on mnemonic is
  off (commented out, kept as a rollback while edge proves itself); once it has, remove
  it and /root/.vdirsyncer there.
- mail on the edge, phase A LIVE 2026-11-29: secrets in the vault, IMAPS login from
  outside works, getmail fetched the 13 INBOX messages, a test send went out through
  Soverin (tls=secure). The test message arrived in Soverin's INBOX/net-oan-my
  via a Soverin mail rule: getmail only fetches INBOX, so mail that Soverin's rules
  move never reaches the new mailbox. The rules are ported (roles/mail/files/readefries.sieve,
  tested with sieve-test, 2026-11-29). Next: switch the rules off at Soverin (except the
  forward of the kids' mail to their mum, with "keep a copy"); what they already filed
  out of INBOX comes over with imapsync.
  Family mailboxes DONE 2026-11-29: piter, hannah, obe, geertje on the edge
  (mail_mailboxes in host_vars/edge.yaml, passwords in the vault + .env.secrets),
  getmail -> mail-route -> Postfix virtual -> Dovecot; Unknown folder for addresses
  that aren't listed; sender check per login. Per person, still to do: imapsync their
  Soverin mailbox, delete the Soverin account, add their addresses as aliases on
  readefries@ at Soverin, set up their phone. Arthur + Elizabeth (calendar only):
  calendars to Radicale, then drop those Soverin accounts too. Open questions: mail
  sent through the edge to our own domains is delivered locally (no Soverin forward to
  Hotmail for the kids' mail sent from here; addresses that exist only at Soverin would
  land in Unknown); postmaster@/abuse@ are aliases of readefries (2026-11-29). Arthur/Elizabeth have
  xs4some.nl addresses at Soverin but only use the calendar; nothing to route. Then set up Thunderbird + the Sieve add-on; then imapsync. Original plan: a `mail` jail (10.20.0.30) with
  Dovecot 2.3 (IMAPS 993, LMTP, Pigeonhole sieve on delivery, ManageSieve 4190 for
  Thunderbird's Sieve add-on), getmail6 pulling readefries@xs4some.nl (the Soverin
  catch-all) over IMAP every few minutes WITHOUT deleting (trial) and delivering over
  LMTP, and postfix-sasl as submission server (587, auth via Dovecot) relaying through
  smtp.soverin.net:587 with that account. MX stays at Soverin, port 25 stays closed.
  TLS: the edge's Caddy gets the cert for mail.xs4some.nl; the mail jail reads Caddy's
  certificate dir read-only and reloads on change. Secrets in the vault:
  mail_soverin_password, mail_user_password. Backup: the maildirs, from the edge.
  Phase B 2026-11-30: Postfix on 25 + Rspamd (log only) + unbound live, MX still at
  Soverin; Junk/Trash expunge after 7d. Left: TLSA record, MTA-STS policy (web repo),
  wait 7d, MX switch, TLS `encrypt`, reject score 15, getmail gone (see mail/README.md).
- automations: NOT to the edge (the hallway motion light must work without internet).
  Router container later, together with zigbee2mqtt + p1meter once the USB hub is in.
- retire mnemonic (the machine in the utility closet): what the RB5009 can't take
  moves to a FreeBSD VPS ("edge node"). Planned in another session; the split below
  is a first draft by service — correct it where that session decided otherwise.
  Already off mnemonic: AdGuard + Mosquitto (router containers), websites/MTA-STS
  (Codeberg Pages), remote access (WireGuard on the router).
    | service | where | why / open question |
    |---|---|---|
    | ingress (Caddy) | VPS | public entry + LE certs; LAN-only routes (@lan) need a WireGuard path back home |
    | vaultwarden, pocket_id, caldav | VPS | small, stateful, internet-facing already |
    | metrics (Grafana/VM/Telegraf) | VPS | ~1.2 GB RAM, too big for the router; scrapes home over WireGuard |
    | syncthing | VPS? | depends on where the synced devices are; data size? |
    | backup (rclone -> Filen) | VPS | follows the data |
    | immich + redis | VPS? | ~24 GB library + pgdata; VPS storage cost vs keeping a box at home |
    | codeberg_runner_bsd | retired 2026-12-01 | removed from the repo; jail stopped, boot off (`bastille destroy` it, and delete the runner in Codeberg's settings) |
    | zigbee2mqtt | done 2026-12-01 | ConBee on the router hub (serial published as RFC 2217 on TCP 7002), Z2M 2.14.3 container with a proxy; jail stopped, boot off. Backup: pulled from the router by the backup jail |
    | p1meter | done 2026-12-01 | cable on the router's USB hub (serial published as TCP 7001), collector is a router container; jail stopped, boot off |
    | automations | home or VPS | tiny, only needs Mosquitto (router) reachable |
    | unifi | home or VPS | APs must reach the controller (L3 inform URL over WireGuard works); APs keep running without it |
  Edge status: phase 1 (base) DONE 2026-11-28 — FreeBSD 15.1-p7 (pkgbase), Ansible
  `--limit edge` (edge_nodes, roles/edge-base): doas only for wheel, root without
  password, SSH keys only + blocklistd, syslogd off the network, pf (only 22 open)
  loaded with an automatic rollback, IPv6 gateway (nuageinit left it out), ZFS ARC
  1 GiB. Reinstalled once that day: a forced `pkg delete` of a lib32 base package took
  the FreeBSD-set-* metas with it and `pkg autoremove` then wiped the base system.
  On pkgbase: never `pkg delete -f` a FreeBSD-* package, always `autoremove -n` first.
  The 201 leftover -dbg/-lib32/-dev/tests packages can be cleaned up deliberately.
  Phase 2 DONE 2026-11-28: Bastille (jails on bastille0, 10.20.0.0/24 + ULA
  fd00:20::/64, NAT/NAT66 out: OVH routes only the VPS's single IPv6 address), the
  wg-edge tunnel (router/rb5009-wireguard-edge.rsc; edge reaches only the home jails),
  and the edge's own ingress (same `ingress` role, per-host `ingress_sites`; pf rdr
  80/443 + 443/udp on both families; test page https://edge.xs4some.nl). Jails use
  Cloudflare/OVH DNS: Quad9 answers REFUSED to this OVH address.
  pocket_id MOVED 2026-11-28: jail on the edge (10.20.0.20), data copied (3 users),
  auth.xs4some.nl CNAME -> edge.xs4some.nl, Grafana login verified; `auth` is only in
  the edge's ingress_sites now. Left over:
    - DONE 2026-11-28: the edge has its own backup jail (same role, jobs in
      host_vars/edge.yaml; host_vars REPLACE group_vars' backup_jobs AND
      backup_sync_jobs, so set both) and the alerting role (curl added; router-image
      check and CARP alert stay mnemonic-only). pocket_id backs up from the edge to the
      same filen:/backups/pocket_id; mnemonic's job for it is gone.
    - mnemonic: the stopped pocket_id jail (rollback copy) and its rc.conf alias
      (ifconfig_rge0_alias3, 172.16.3.20). Don't run the pocket_id role on mnemonic to
      remove it: as standby it drops alias3, and a gap in the aliasN numbering stops
      netif at boot (immich_ml is alias4). Renumber or remove deliberately. Also its
      stale read-only mount in mnemonic's backup jail fstab (/mnt/pocket_id).
    - the moving recipe that worked: role made edge-aware (template copy + loopback
      create), stop on mnemonic, sqlite WAL checkpoint + integrity check, tar across,
      chown inside the jail; key in the edge's ingress_sites and mnemonic's Caddy
      pointed at the edge jail over wg-edge for the DNS TTL; then the CNAME. Restart
      Caddy on the edge if it tried ACME before DNS moved (it backs off to ZeroSSL).
  caldav MOVED 2026-11-28: jail on the edge (10.20.0.14), 8680 items, sharing-test
  89/89, feeds + Soverin sync working, backup from the edge; caldav.xs4some.nl CNAME ->
  edge.xs4some.nl. mnemonic's caldav jail stopped, boot off (rollback copy).
  AdGuard rewrite dropped and `caldav` removed from mnemonic's ingress_sites
  (2026-11-28): home devices and the Soverin sync go straight to the edge now.
  For later moves: a service on the edge needs no AdGuard rewrite; drop its rewrite
  (live via the UI, and in router/adguard/AdGuardHome.yaml), wait out the TTL, then
  take it off mnemonic's ingress_sites.
  unifi MOVED 2026-11-28: jail on the edge (10.20.0.22), data dir copied cold (same
  unifi10/mongodb70 versions), 2 APs + the Flex Mini switch adopted there, informing
  and STUN to 10.20.0.22 over wg-edge; backup from the edge. mnemonic's unifi jail is
  stopped, boot off, unifi_enable=NO in its rc.conf (rollback copy).
  Gotchas for next time: the controller stores its inform host in the db
  (setting super_mgmt.override_inform_host_location, super_identity.hostname) and
  pushes it on every re-provision, so set those to the new address FIRST; then
  `set-inform` per AP. A device that can't be ssh'd (Flex Mini) only re-provisions on
  an "inform ip changed": a temporary socat on the old address + marking the device's
  inform_ip as new in the db did it. "Load Configuration" in the UI is NOT provision.
  UI DONE: AdGuard rewrite unifi.xs4some.nl -> 10.20.0.11 (edge ingress over the
  tunnel; AdGuard returns no AAAA for it, so clients take the tunnel), CNAME -> edge
  for the certificate, served by the edge's ingress only. From outside: 403. This is
  the pattern for every LAN-only service on the edge (wg-home clients route
  10.20.0.0/24 since 2026-11-28; the phone needs its regenerated config).
  vaultwarden MOVED 2026-11-28: jail on the edge (10.20.0.9), 4 users / 1219 ciphers
  checked on both sides, backup from the edge, CNAME -> edge, AdGuard rewrite ->
  10.20.0.11 (home takes the tunnel, so /admin stays LAN-only), served by the edge's
  ingress only. mnemonic's jail stopped, boot off; extra pre-move copy in
  /root/vaultwarden-data-premove-20261128.tgz on mnemonic (delete with the cleanup).
  metrics MOVED 2026-11-28: jail on the edge (10.20.0.25) with VictoriaMetrics +
  Grafana data, Telegraf reading MQTT (router) and the router's SNMP over wg-edge,
  mnemonic's host Telegraf pushing there; grafana.xs4some.nl like unifi (AdGuard ->
  10.20.0.11, CNAME -> edge for the cert, edge ingress only). The jail's /etc/hosts maps
  auth.xs4some.nl to the edge ingress (hairpin: jails can't reach the host's own
  public address through pf rdr). mnemonic's metrics jail stopped, boot off.
  Left on mnemonic: syncthing, automations, immich + redis, the
  stopped rollback jails (dns, mqtt, pocket_id, caldav, unifi, vaultwarden, metrics),
  codeberg runner (retired 2026-12-01). The edge reports its own host metrics too (host-metrics
  role, `host` dropdown on the Homelab dashboard) and runs ntpd.
  Also: the host-side checks (alerting role), net-recover and host-metrics go with
  mnemonic; the Soverin vdirsyncer pairs (vdirsyncer item below, part C) should be
  gone or moved first.
- mnemonic's NIC (rge0, Realtek 2.5G) stops passing traffic after EVERY router reboot:
  link up on both ends, but no ARP answers until the interface is bounced. Seen
  2026-11-12 three times (device-mode reboot, the 7.25.1 upgrade, the firmware reboot),
  with both the old and the new if_rge.ko.
    1. DONE 2026-11-12: devd LINK_UP rule + net-recover-linkup.sh bounces within ~30s
       of the router being back (tested on an epair and with a real rge0 bounce; not
       yet through a real router reboot — check /var/log/net-recover.log after the
       next one).
    2. Still open, but mostly moot now: net-recover.sh (cron) merges two outages when
       the second starts before its next once-a-minute run, so it skipped its bounce
       and rebooted (19:21 on 2026-11-12). The link-up script bounces per link event,
       so this only matters if that fails.
- after a few quiet days (cut over 2026-11-12): DNS + MQTT cleanup on mnemonic and in
  the repo. AdGuard and Mosquitto now run as containers on the RB5009; the `dns` and
  `mqtt` jails are stopped with `boot off`, kept only for rollback. Checklist:
  router/README.md, "After a few quiet days: repo cleanup".
- the ESP32 doorbell is dead (hardware; no DHCP lease, no MQTT data in 30 days, won't
  come back up — 2026-11-12). doorbell.yaml(.j2) stays for a repair or replacement;
  its broker is 172.16.3.15, which is still right. Drop the config if it's retired.
- planned reboot of mnemonic (needs someone at home): the 2026-11-12 host upgrade
  installed realtek-rge-kmod built for 15.1 (the old one was a 15.0 build); the new
  if_rge.ko only loads on the next boot. Fallbacks if the NIC doesn't come up: boot
  environment `pre-pkg-20261112` (bectl / loader menu) or the old module at
  /boot/modules/if_rge.ko.pre-20261112.
- zigbee2mqtt is stuck on node20: node20 went EOL 2026-04 and left the pkg repo, and so
  did the comms/zigbee2mqtt package (installed: 2.0.0). simdjson stays `pkg lock`ed
  (5.0.5) in that jail only, because the last node20 build links libsimdjson.so.34 and
  the repo's simdjson 5.1.1 ships .so.36. Way out: z2m from source on node24 in the jail
  (pnpm + a native serialport build, needs python/gmake), or as a container on the
  RB5009 (needs the ConBee on the router via a USB hub, and USB serial passthrough).
  syncthing was moved to node24 on 2026-11-12 and its simdjson lock removed.
- immich exposure: settled as LAN-only for now, NOT public (see jails/immich/README.md).
  Note podman on FreeBSD is rootful-only either way — the thing that was rejected is
  `--privileged`, which is only needed for GPU transcoding. If immich ends up genuinely
  unreachable from the WAN, that trade is worth revisiting.
- get vdirsyncer off the host: py312-vdirsyncer runs from root's crontab on mnemonic
  (`*/10`, config in /root/.vdirsyncer/config, status in /root/.vdirsyncer/status/,
  log /var/log/vdirsyncer-sync.log). Hand-made and not in the repo. Dropping it also
  drops its py312-* dependencies from the host (python312 itself stays, for
  glib/podman and Ansible). Findings (2026-11-28) — it does three separate jobs:
    - Soverin <-> Radicale, bidirectional: 5 calendars (readefries personal, hannah,
      piter, elizabeth personal, arthur) + 3 address books (readefries, hannah, piter).
      STILL IN USE: the log shows writes both ways (e.g. 195 updates to soverin_piter,
      219 to radicale_readefries_personal), so someone still edits in Soverin. Open
      question: who/which device. Until that's settled these pairs need a home.
    - feeds, one-way (`a wins`): Dutch holidays (thunderbird.net .ics) and the Breda
      trash calendar into readefries/holidays and readefries/trash. Long-term, not a
      migration leftover; Radicale can't fetch these itself.
    - mirrors of hannah/calendar and piter/calendar into readefries/hannah and
      readefries/piter, so readefries's client discovers them. Faithful (155/155 and
      1193/1193 items).
    - every storage goes via https://caldav.xs4some.nl (ingress + public DNS); ~3700
      "Name could not be resolved" errors in the log. From inside the jail it can use
      172.16.3.14:5232 directly.
  Plan, three independent parts:
    A. mirrors -> Radicale 3.9.1's native map sharing (`[sharing] collection_by_map`,
       shares in collection-db/sharing.csv, API under /.sharing/v1/). New code (2026):
       test on a second Radicale instance with a copy of the collections first.
       TESTED 2026-11-28, 28/28 (jails/caldav/scripts/sharing-test.sh): second
       instance in the caldav jail on 172.16.3.14:5233, config + copy of the collections
       (from snapshot caldav/root@pre-sharing-test-20261128) in /var/tmp/radicale-test/.
       Discovery lists readefries/{hannah,piter}-shared with the source's display name,
       writes go both ways, ctag + sync-token + sync-collection REPORT follow changes on
       either side, nobody else gains access, users can't create shares. Works with the
       UNCHANGED rights file and a hand-written sharing.csv, so prod needs only:
         - files/config: `[sharing]` `type = csv`, `collection_by_map = true`
         - collection-db/sharing.csv (under the collections dir, so already in the
           backup) from Ansible, one `map;/readefries/<kid>-shared/;/<kid>/calendar/;
           none;<kid>;readefries;rw;True;True;False;False;0;0;;` line per kid. Owner
           must be the kid, not readefries: the web UI hides map shares the viewer
           owns (CollectionsScene.js `_show_collections`), CalDAV clients don't care
       DONE 2026-11-28: deployed (448a6fb, 8 shares incl. elizabeth/arthur, 89/89 on
       prod), checked against Soverin (all 8 pairs identical by UID). The two
       readefries_mirror_* pairs are out of /root/.vdirsyncer/config (backup:
       config.pre-mirror-removal-20261128, old status in status-removed-20261128/),
       and the copies readefries/hannah + readefries/piter are deleted. Snapshots
       caldav/root@pre-sharing-20261128 and @pre-mirror-delete-20261128 can go after
       a quiet week.
    B. feeds -> a small cron in the caldav jail (or vdirsyncer for just these two), or
       subscribe to the .ics URLs in the client instead.
       DONE 2026-11-28: vdirsyncer in the caldav jail, hourly, `caldav_feeds` in
       group_vars (jails/caldav/README.md "Feeds"). Sync status carried over, counts
       unchanged (33 holidays, 42 trash days). The feed pairs are out of the host
       config (backup: config.pre-feeds-removal-20261128). Snapshot
       caldav/root@pre-feeds-20261128 can go after a quiet week.
    C. Soverin pairs -> into the caldav jail (Ansible template, vault secrets, Radicale
       side on 172.16.3.14:5232, COPY the status dir or it re-syncs from scratch) until
       Soverin is retired; then final export and drop them.
  Cutover per part: ZFS snapshot + per-collection UID counts, comment out (don't
  delete) the host cron, deploy, compare, watch a week. Rollback: re-enable the host
  cron, `zfs rollback` if data went wrong. Cleanup: pkg delete py312-vdirsyncer +
  autoremove on the host, remove /root/.vdirsyncer and the root cron, caldav README.

DONE:
- quad9 as default resolver for jails and host — `upstream_resolvers` in group_vars,
  rendered into resolv.conf by bastille-install.
- jails on latest ports — `pkg_branch: latest` + nightly snapshotted
  jail-pkg-upgrade.sh. p1meter and metrics were still on quarterly (created after the
  last bastille-install run); fixed 2026-11-12 by re-running `--tags bootstrap`.
  Re-run that after creating a new jail if its template didn't inherit the override.
- 🐒 BIMI logo for xs4some.nl — lives in codeberg.org/readefries/web
  (static/.well-known/bimi/logo.svg), served by Codeberg Pages.
- RETIRED (2026-11-11): tailscale. Remote access is WireGuard on the router now
  (router/rb5009-wireguard.rsc); tailscaled, its role and IPv4 forwarding on mnemonic
  are gone.
- OBSOLETE (2026-09, asgard decommissioned/hardware sold): the three two-host items
  (mnemonic/asgard handover, authdns on both hosts, asgard mirroring 172.16.2.0/24).
  mnemonic is the only host now; see jails/host-config/ansible/inventory.
