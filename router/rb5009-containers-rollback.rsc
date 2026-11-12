# Rollback for rb5009-containers-cutover.rsc: give .7 / .15 back to the jails.
#
# On the router:   /import file=rb5009-containers-rollback.rsc verbose=yes
# then on mnemonic:
#     sudo bastille start dns
#     sudo bastille start mqtt
#
# The containers go back to their staging addresses and keep running there, so the
# rollback doesn't lose the deployment — fix whatever broke and cut over again.

/container stop adguard,mosquitto
:delay 5s

/interface veth
set [find name=veth-adguard] address=172.16.3.40/22,2a02:a457:f2c0::40/64 \
    comment="container: adguard (staging .40, cutover -> .7)"
set [find name=veth-mosquitto] address=172.16.3.41/22,2a02:a457:f2c0::41/64 \
    comment="container: mosquitto (staging .41, cutover -> .15)"

/ip arp remove [find address=172.16.3.7 dynamic=yes]
/ip arp remove [find address=172.16.3.15 dynamic=yes]
/ipv6 neighbor remove [find address=2a02:a457:f2c0::7]
/ipv6 neighbor remove [find address=2a02:a457:f2c0::15]

/container start adguard,mosquitto
