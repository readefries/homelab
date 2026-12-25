# Moves the KPN WAN from the S-RJ01 module in the SFP+ cage to ether1, on the running
# router. Run once, from the LAN, with the KPN cable STILL in the SFP:
#   /import file=rb5009-wan-ether1.rsc verbose=yes
# Then move the cable to ether1. Internet is down from the import until PPPoE is back;
# the LAN and access to the router are not affected. Not needed after a reset:
# rb5009-prestage.rsc sets up ether1 directly.
#
# Verify (1 or 2.5 Gbps; connected with mtu 1500; bound):
#   /interface ethernet monitor ether1 once
#   /interface pppoe-client monitor pppoe-kpn once
#   /ipv6 dhcp-client print
# Only then, and before pulling the module:
#   /interface ethernet set sfp-sfpplus mtu=1500 disabled=yes comment="unused"
#
# Rollback (before that last step), with the cable back in the SFP:
#   /interface vlan set vlan6-kpn interface=sfp-sfpplus
#   /interface ethernet reset-mac-address ether1
#   /interface ethernet set sfp-sfpplus mac-address=1C:0B:8B:16:FB:98

# Out of the LAN bridge first, so that KPN is never connected to the LAN.
/interface bridge port remove [find interface=ether1]
# The UCG Fiber's WAN MAC moves along; two ports must not share it.
/interface ethernet reset-mac-address [find default-name=sfp-sfpplus1]
/interface ethernet set [find default-name=ether1] mtu=1512 mac-address=1C:0B:8B:16:FB:98 \
    auto-negotiation=yes poe-out=off comment="KPN (copper to fibre box; VLAN 6 PPPoE)"
# PPPoE, firewall, IPv6, UPnP and the upload limit all follow vlan6-kpn / pppoe-kpn.
/interface vlan set [find name=vlan6-kpn] interface=ether1
