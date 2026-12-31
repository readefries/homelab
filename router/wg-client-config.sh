#!/bin/sh
# Writes the WireGuard config file for one wg-home peer, built from what the router
# holds for it (rb5009-wireguard.rsc generates the keys there, private-key=auto).
#
#   router/wg-client-config.sh <peer-name> [admin@router]
#   -> ./<peer-name>.conf, mode 600
#
# The file contains the device's PRIVATE KEY (and its preshared key, if the peer has
# one): move it to the device (WireGuard app →
# import from file), then delete it. Need a QR code instead? `qrencode -t ansiutf8 <
# <peer-name>.conf` shows one in the terminal for the app to scan.
#
# Run it in your own terminal. Its output must not end up in logs or chat sessions.
set -eu

peer=${1:?usage: $0 <peer-name> [admin@router]}
router=${2:-admin@172.16.3.254}
# The router only accepts ssh from the LAN; the shell container also takes wg-home clients.
jump=${WG_JUMP:-readefries@172.16.3.46}

# One ssh call. RouterOS prints lists separated by ';' and ends lines in CRLF.
values=$(ssh -o BatchMode=yes -o ConnectTimeout=10 -J "$jump" "$router" "{ :local p [/interface wireguard peers find name=\"$peer\"]; :if ([:len \$p] = 1) do={ :foreach k in={\"private-key\";\"preshared-key\";\"client-address\";\"client-dns\";\"client-allowed-address\";\"client-endpoint\"} do={ :put (\$k . \"=\" . [:tostr [/interface wireguard peers get \$p \$k]]) }; :put (\"server-key=\" . [/interface wireguard get [find name=wg-home] public-key]); :put (\"port=\" . [/interface wireguard get [find name=wg-home] listen-port]) } else={ :put \"nopeer\" } }" | tr -d '\r' | tr ';' ',') || { echo "cannot reach $router via $jump" >&2; exit 1; }
case $values in
  *nopeer*) echo "no peer named '$peer' on $router" >&2; exit 1 ;;
  *private-key=?*) ;;
  *) echo "cannot reach $router via $jump, or it holds no key for '$peer'" >&2; exit 1 ;;
esac
get() { printf '%s\n' "$values" | sed -n "s/^$1=//p"; }

private_key=$(get private-key)
preshared_key=$(get preshared-key)
address=$(get client-address)
dns=$(get client-dns)
allowed=$(get client-allowed-address)
endpoint=$(get client-endpoint)
server_key=$(get server-key)
port=$(get port)
for v in "$address" "$dns" "$allowed" "$endpoint" "$server_key" "$port"; do
  [ -n "$v" ] || { echo "the router returned incomplete settings for '$peer'" >&2; exit 1; }
done

umask 077
cat >"$peer.conf" <<EOF
[Interface]
PrivateKey = $private_key
Address = $address
DNS = $dns

[Peer]
PublicKey = $server_key
${preshared_key:+PresharedKey = $preshared_key}
Endpoint = $endpoint:$port
AllowedIPs = $allowed
EOF
echo "wrote $peer.conf (contains the private key — delete it once imported)"
