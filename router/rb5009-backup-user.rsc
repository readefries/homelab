# Read access for mnemonic's backup jail, so it can pull the router containers' state
# (usb1/zigbee2mqtt, usb1/adguard/conf, usb1/mosquitto/data) over SFTP and ship it to
# Filen. See jails/backup/files/router-pull.sh and backup_router_jobs in group_vars.
# Status: applied 2026-12-01.
#
# What the key can do: SFTP needs the `ftp` policy, and RouterOS gives that policy file
# WRITE access too, so a stolen key could change or delete files on the router. Hence
# the limits: key-only (no usable password), usable only from the backup jail's IP, and
# no policy beyond ssh, ftp and read (no api/winbox/web/telnet/reboot/write/policy).
#
# Setup (the key is created by the `backup` Ansible role in the jail):
#   1. ansible-playbook ... --tags backup            # creates /root/.ssh/router_backup
#   2. fetch the public key from the jail and put it on the router:
#        doas cat /usr/local/bastille/jails/backup/root/root/.ssh/router_backup.pub
#        scp router_backup.pub router:backup-jail.pub
#   3. import this file, then:
#        /user ssh-keys import public-key-file=backup-jail.pub user=backup
#        /file remove backup-jail.pub
/user group
add name=backup policy=ssh,ftp,read,!local,!telnet,!reboot,!write,!policy,!test,!winbox,!password,!web,!sniff,!sensitive,!api,!romon,!rest-api comment="mnemonic backup jail: SFTP read of container state"
/user
# The password is random and thrown away: with a key imported, password login is off
# for this user (/ip ssh password-authentication=yes-if-no-key).
add name=backup group=backup address=172.16.3.10/32 password=REPLACE-WITH-RANDOM comment="backup jail 172.16.3.10, key only"
