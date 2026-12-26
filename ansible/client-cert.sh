#!/usr/bin/env bash
# Issue a client certificate, so that an app gets through Caddy from outside the LAN:
#   ansible/client-cert.sh <name>        e.g. phone-immich
# Writes <name>.p12 and its password to ~/.local/share/homelab-client-certs/ (delete both
# once imported) and prints the fingerprint to add to the site in linux/caddy/Caddyfile.
# The CA key is in the vault (client_ca_key), the CA certificate in linux/caddy/client-ca.pem.
set -euo pipefail
umask 077
cd "$(dirname "$(readlink -f "$0")")"
name=${1:-}
[[ $name =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "usage: $0 <name> (a-z, 0-9, -)" >&2; exit 2; }
command -v ansible >/dev/null || exec distrobox enter develop -- "$PWD/client-cert.sh" "$name"

out=~/.local/share/homelab-client-certs
[[ ! -e $out/$name.p12 ]] || { echo "$out/$name.p12 already exists" >&2; exit 1; }
mkdir -p "$out"
tmp=$(mktemp -d /dev/shm/client-cert.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

ANSIBLE_STDOUT_CALLBACK=ansible.builtin.default ANSIBLE_CALLBACK_RESULT_FORMAT=json ANSIBLE_NOCOLOR=1 \
  ansible -i inventory localhost -m debug -a 'var=client_ca_key' \
  | python3 -Ic 'import json,sys; t=sys.stdin.read(); print(json.loads(t[t.index("{"):])["client_ca_key"])' >"$tmp/ca.key"

# RSA: Sailfish's Qt 5.6 is old, and this is the key type it surely takes.
openssl req -new -newkey rsa:3072 -noenc -keyout "$tmp/key" -out "$tmp/csr" -subj "/CN=$name" 2>/dev/null
printf '%s\n' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature' \
  'extendedKeyUsage=clientAuth' >"$tmp/ext"
openssl x509 -req -in "$tmp/csr" -CA ../linux/caddy/client-ca.pem -CAkey "$tmp/ca.key" \
  -days 365 -sha256 -extfile "$tmp/ext" -out "$tmp/crt" 2>/dev/null
openssl verify -purpose sslclient -CAfile ../linux/caddy/client-ca.pem "$tmp/crt" >/dev/null

# Short enough to type on a phone; no look-alike characters.
python3 -Ic 'import secrets; print("".join(secrets.choice("abcdefghjkmnpqrstuvwxyz23456789") for _ in range(14)))' >"$tmp/password"
openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/crt" -name "$name" \
  -passout "file:$tmp/password" -out "$tmp/p12"
mv "$tmp/p12" "$out/$name.p12"
mv "$tmp/password" "$out/$name.password"

echo "$out/$name.p12 (password in $name.password)"
echo "expires:     $(openssl x509 -in "$tmp/crt" -noout -enddate | cut -d= -f2)"
echo "fingerprint: $(openssl x509 -in "$tmp/crt" -outform der | sha256sum | cut -d' ' -f1)"
