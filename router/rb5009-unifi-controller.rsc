# UniFi controller cutover to the Debian edge host at 172.16.31.1.
# DHCP option 43 TLV: 01 04, then the controller IPv4 address.
/ip dhcp-server option
:if ([:len [find name=unifi-inform]] = 0) do={
    add name=unifi-inform code=43 value="0x0104AC101F01" force=yes
} else={
    set [find name=unifi-inform] value="0x0104AC101F01" force=yes
}

/ip dhcp-server network set [find address=172.16.0.0/22] dhcp-option=unifi-inform

# Compatibility bridge for devices that still hold the retired FreeBSD jail's
# inform URL. New inform responses point them at 172.16.31.1 directly.
/ip firewall nat
:if ([:len [find comment="unifi: retired controller inform bridge"]] = 0) do={
    add chain=dstnat src-address=172.16.0.0/22 dst-address=10.20.0.22 \
        protocol=tcp dst-port=8080 action=dst-nat \
        to-addresses=172.16.31.1 to-ports=8080 \
        comment="unifi: retired controller inform bridge"
}
