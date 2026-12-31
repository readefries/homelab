#!/bin/sh
# Start sshd with state from the mounted /config:
#   /config/authorized_keys          the public key(s) allowed to log in (required)
#   /config/ssh/ssh_host_mldsa44_ed25519_key
#                                    generated on first start, then kept, so the host key
#                                    survives image updates and clients don't get a warning
set -eu
mkdir -p /config/ssh
if [ ! -f /config/authorized_keys ]; then
    echo "ERROR: /config/authorized_keys is missing; put your public key there" >&2
    exit 1
fi
HOSTKEY=/config/ssh/ssh_host_mldsa44_ed25519_key
[ -f "$HOSTKEY" ] || ssh-keygen -q -t mldsa44-ed25519 -N '' -f "$HOSTKEY"
chmod 600 "$HOSTKEY"
# /home/readefries is a mounted volume that may arrive owned by root.
# sshd's StrictModes refuses a home that is group/other-writable; a directory made by
# RouterOS's /file add can arrive that way (found 2026-12-02), so set the mode explicitly.
chown readefries:readefries /home/readefries
chmod 755 /home/readefries
install -d -m 700 -o readefries -g readefries /home/readefries/.ssh
install -m 600 -o readefries -g readefries /config/authorized_keys /home/readefries/.ssh/authorized_keys
ls -ld /home/readefries /home/readefries/.ssh /home/readefries/.ssh/authorized_keys
exec /usr/sbin/sshd -D -e
