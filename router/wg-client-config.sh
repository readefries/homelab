#!/bin/sh
# Writes the WireGuard config file for one wg-home peer, built from what the router
# holds for it (rb5009-wireguard.rsc generates the keys there, private-key=auto).
#
#   router/wg-client-config.sh <peer-name> [admin@router]
#   -> ./<peer-name>.conf, mode 600
#
# The file contains the device's PRIVATE KEY: move it to the device (WireGuard app →
# import from file), then delete it. Need a QR code instead? `qrencode -t ansiutf8 <
# <peer-name>.conf` shows one in the terminal for the app to scan.
#
# Run it in your own terminal. Its output must not end up in logs or chat sessions.
set -eu

peer=${1:?usage: $0 <peer-name> [admin@router]}
router=${2:-admin@172.16.3.254}

# One ssh call per value; RouterOS prints lists separated by ';' and ends lines in CRLF.
get() {
  ssh -o BatchMode=yes "$router" ":put [$1]" | tr -d '\r' | tr ';' ','
}
peer_get() { get "/interface wireguard peers get [find name=\"$peer\"] $1"; }

private_key=$(peer_get private-key)
[ -n "$private_key" ] || { echo "no peer named '$peer' on $router" >&2; exit 1; }
address=$(peer_get client-address)
dns=$(peer_get client-dns)
allowed=$(peer_get client-allowed-address)
endpoint=$(peer_get client-endpoint)
server_key=$(get '/interface wireguard get [find name=wg-home] public-key')
port=$(get '/interface wireguard get [find name=wg-home] listen-port')

umask 077
cat >"$peer.conf" <<EOF
[Interface]
PrivateKey = $private_key
Address = $address
DNS = $dns

[Peer]
PublicKey = $server_key
Endpoint = $endpoint:$port
AllowedIPs = $allowed
EOF
echo "wrote $peer.conf (contains the private key — delete it once imported)"
