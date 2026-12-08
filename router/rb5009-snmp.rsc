# RB5009 SNMP: read-only SNMPv3 for the metrics jail's Telegraf (Grafana's Router
# dashboard), and nothing else. Applied 2026-11-05.
#
# - SNMPv3 authPriv only (SHA1 auth + AES encryption), community/user `metrics`,
#   answering the metrics source on the LAN and the Debian edge tunnel.
# - The factory `public` community (v1/v2c, no auth, addresses ::/0) can't be removed;
#   it's locked to ::1 with no read access, so enabling SNMP doesn't expose the router
#   to unauthenticated reads from the whole LAN.
# - No firewall change: the input chain already accepts the LAN (rule "in: LAN") and
#   drops the WAN, so UDP 161 is reachable from the jail and nowhere outside.
# - No traps.
#
# The two passphrases are in the Ansible vault (metrics_router_snmp_auth_password /
# metrics_router_snmp_priv_password) and in .env.secrets (ROUTER_SNMP_AUTH_PASSWORD /
# ROUTER_SNMP_PRIV_PASSWORD). Substitute them for the placeholders before importing:
#   /import file=rb5009-snmp.rsc verbose=yes

/snmp community set [find default=yes] addresses=::1/128 read-access=no write-access=no
/snmp community add name=metrics addresses=172.16.3.25/32,172.16.31.1/32 security=private \
    authentication-protocol=SHA1 authentication-password="<AUTH_PASSWORD>" \
    encryption-protocol=AES encryption-password="<PRIV_PASSWORD>" \
    read-access=yes write-access=no
/snmp set enabled=yes contact="" location="" trap-generators="" trap-version=3
