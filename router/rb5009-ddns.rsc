# Keeps mnemonic.xs4some.nl (deSEC) pointed at the router's own WAN address.
# Applied 2026-12-25. The name is a leftover of the old server; it now means "home".
#   /import file=rb5009-ddns.rsc verbose=yes
#
# First put a deSEC token in the file usb1/backup/config/desec-token (no newline). Use a
# token that may only change this one record: it is stored on the router in plain text.
# Its policies at deSEC: a default one (all empty, no write), plus A and AAAA with domain
# xs4some.nl, subname mnemonic and write on. deSEC allows one update a minute per domain.
#
# The script finds the address on whatever interface is in the WAN list, so it works for
# KPN (PPPoE, on-up below) and Ziggo (DHCP, rb5009-wan-ziggo.rsc). IPv4 only: the empty
# myipv6 removes any AAAA. Test: /system script run ddns-desec, then /log print.
/system script add name=ddns-desec dont-require-permissions=yes policy=read,write,test source={
    :local host "mnemonic.xs4some.nl"
    :local ip ""
    :foreach m in=[/interface list member find list=WAN] do={
        :local i [/interface list member get $m interface]
        :foreach a in=[/ip address find interface=$i disabled=no] do={ :set ip [:tostr [/ip address get $a address]] }
    }
    :if ([:len $ip] = 0) do={ :log warning "ddns: no WAN address"; :error "no WAN address" }
    :set ip [:pick $ip 0 [:find $ip "/"]]
    :local token [/file get usb1/backup/config/desec-token contents]
    :local done false
    :for n from=1 to=5 do={
        :if (!$done) do={
            :do {
                /tool fetch output=none http-header-field=("Authorization: Token " . $token) \
                    url=("https://update.dedyn.io/?hostname=" . $host . "&myipv4=" . $ip . "&myipv6=")
                :set done true
                :log info ("ddns: " . $host . " = " . $ip)
            } on-error={ :log warning ("ddns: attempt " . $n . " failed"); :delay 65s }
        }
    }
}

# KPN: run it whenever PPPoE comes up.
/ppp profile add name=wan copy-from=default on-up=":delay 5s; /system script run ddns-desec"
/interface pppoe-client set [find name=pppoe-kpn] profile=wan
