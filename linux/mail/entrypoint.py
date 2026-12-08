#!/usr/bin/env python3
import json
import os
import subprocess
from pathlib import Path


CONFIG = json.loads(Path("/etc/mail-recovery/mailboxes.json").read_text())
VMAIL_ROOT = Path("/var/mail/vhosts")
GETMAIL_ROOT = Path("/var/lib/getmail")
TLS_ROOT = Path("/etc/mail-recovery/tls")


def write(path: str, content: str, mode: int = 0o644) -> None:
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content)
    target.chmod(mode)


def addresses(mailbox: dict) -> list[str]:
    return [mailbox["login"], *mailbox.get("aliases", [])]


def destinations(mailbox: dict) -> str:
    return ", ".join([mailbox["login"], *mailbox.get("copy_to", [])])


def required_env(name: str) -> str:
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit(f"Required environment variable {name} is not set")
    return value


def generate_tls() -> None:
    cert = TLS_ROOT / "fullchain.pem"
    key = TLS_ROOT / "key.pem"
    if cert.exists() and key.exists():
        return

    TLS_ROOT.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "2",
            "-subj",
            f"/CN={CONFIG['hostname']}",
            "-keyout",
            str(key),
            "-out",
            str(cert),
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    key.chmod(0o600)


def configure_dovecot() -> None:
    users = []
    for mailbox in CONFIG["mailboxes"]:
        password = required_env(mailbox["password_env"])
        result = subprocess.run(
            ["doveadm", "pw", "-s", "BLF-CRYPT", "-p", password],
            check=True,
            capture_output=True,
            text=True,
        )
        users.append(f"{mailbox['login']}:{result.stdout.strip()}")

    write("/etc/dovecot/users", "\n".join(users) + "\n", 0o640)
    write(
        "/etc/dovecot/dovecot.conf",
        f"""protocols = imap lmtp sieve
listen = *, ::
ssl = required
ssl_cert = </etc/mail-recovery/tls/fullchain.pem
ssl_key = </etc/mail-recovery/tls/key.pem
ssl_min_protocol = TLSv1.2

auth_mechanisms = plain login
auth_username_format = %Lu
disable_plaintext_auth = yes
passdb {{
  driver = passwd-file
  args = scheme=BLF-CRYPT username_format=%Lu /etc/dovecot/users
}}
userdb {{
  driver = static
  args = uid=vmail gid=vmail home=/var/mail/vhosts/%d/%n
}}
mail_location = maildir:~/Maildir
mail_privileged_group = vmail
first_valid_uid = 5000

namespace inbox {{
  inbox = yes
  separator = /
  mailbox Drafts {{
    special_use = \\Drafts
    auto = subscribe
  }}
  mailbox Sent {{
    special_use = \\Sent
    auto = subscribe
  }}
  mailbox Junk {{
    special_use = \\Junk
    auto = subscribe
    autoexpunge = 7d
  }}
  mailbox Trash {{
    special_use = \\Trash
    auto = subscribe
    autoexpunge = 7d
  }}
  mailbox Archive {{
    special_use = \\Archive
    auto = create
  }}
  mailbox Unknown {{
    autoexpunge = 30d
  }}
}}

recipient_delimiter = +
service imap-login {{
  inet_listener imap {{
    port = 0
  }}
  inet_listener imaps {{
    port = 993
    ssl = yes
  }}
}}
service lmtp {{
  unix_listener /var/spool/postfix/private/dovecot-lmtp {{
    mode = 0600
    user = postfix
    group = postfix
  }}
}}
service managesieve-login {{
  inet_listener sieve {{
    port = 4190
  }}
}}
service auth {{
  unix_listener /var/spool/postfix/private/auth {{
    mode = 0660
    user = postfix
    group = postfix
  }}
}}
protocol lmtp {{
  postmaster_address = {CONFIG['fallback']}
  mail_plugins = $mail_plugins sieve
}}
protocol imap {{
  mail_max_userip_connections = 30
}}
plugin {{
  sieve = file:~/sieve;active=~/.dovecot.sieve
  sieve_before = /etc/dovecot/sieve-before.sieve
}}
log_path = /dev/stderr
""",
    )
    write(
        "/etc/dovecot/sieve-before.sieve",
        """require ["fileinto", "mailbox"];
if header :is "X-Spam" "Yes" {
  fileinto :create "Junk";
  stop;
}
""",
    )


def configure_postfix() -> None:
    domains = " ".join(CONFIG["domains"])
    relay_host = os.environ.get("MAIL_RELAY_HOST", "smtp.soverin.net")
    relay_port = os.environ.get("MAIL_RELAY_PORT", "587")
    write(
        "/etc/postfix/main.cf",
        f"""compatibility_level = 3.6
myhostname = {CONFIG['hostname']}
mydomain = {CONFIG['domain']}
myorigin = $mydomain
inet_interfaces = all
inet_protocols = all
mydestination =
local_transport = error:local delivery is disabled
mynetworks = 127.0.0.0/8 [::1]/128
relayhost = [{relay_host}]:{relay_port}
smtp_sasl_auth_enable = yes
smtp_sasl_password_maps = lmdb:/etc/postfix/sasl_passwd
smtp_sasl_security_options = noanonymous
smtp_sasl_tls_security_options = noanonymous
smtp_tls_security_level = secure
smtp_tls_CAfile = /etc/ssl/certs/ca-certificates.crt
virtual_mailbox_domains = {domains}
virtual_mailbox_maps = lmdb:/etc/postfix/vmailbox
virtual_alias_maps = lmdb:/etc/postfix/virtual
virtual_transport = lmtp:unix:private/dovecot-lmtp
recipient_delimiter = +
smtpd_sender_login_maps = lmdb:/etc/postfix/sender_logins
smtpd_tls_cert_file = /etc/mail-recovery/tls/fullchain.pem
smtpd_tls_key_file = /etc/mail-recovery/tls/key.pem
smtpd_tls_security_level = may
smtpd_tls_auth_only = yes
smtpd_tls_protocols = >=TLSv1.2
milter_protocol = 6
milter_default_action = accept
milter_mail_macros = i {{mail_addr}} {{client_addr}} {{client_name}} {{auth_authen}}
smtpd_helo_required = yes
smtpd_sasl_type = dovecot
smtpd_sasl_path = private/auth
smtpd_relay_restrictions = permit_sasl_authenticated, reject
smtpd_recipient_restrictions = permit_sasl_authenticated, reject
header_checks = regexp:/etc/postfix/submission_header_checks
message_size_limit = 52428800
mailbox_size_limit = 0
alias_maps =
alias_database =
""",
    )

    write(
        "/etc/postfix/master.cf",
        """smtp inet n - n - - smtpd
  -o smtpd_sasl_auth_enable=no
  -o smtpd_milters=inet:127.0.0.1:11332
  -o smtpd_client_restrictions=
  -o smtpd_relay_restrictions=reject_unauth_destination
  -o smtpd_recipient_restrictions=reject_non_fqdn_recipient,reject_unknown_recipient_domain,reject_unauth_destination
  -o smtpd_tls_security_level=may
  -o smtpd_tls_received_header=yes
submission inet n - n - - smtpd
  -o smtpd_tls_security_level=encrypt
  -o smtpd_sasl_auth_enable=yes
  -o smtpd_client_restrictions=permit_sasl_authenticated,reject
  -o smtpd_relay_restrictions=permit_sasl_authenticated,reject
  -o smtpd_sender_restrictions=reject_sender_login_mismatch,permit_sasl_authenticated,reject
pickup unix n - n 60 1 pickup
cleanup unix n - n - 0 cleanup
qmgr unix n - n 300 1 qmgr
tlsmgr unix - - n 1000? 1 tlsmgr
rewrite unix - - n - - trivial-rewrite
bounce unix - - n - 0 bounce
defer unix - - n - 0 bounce
trace unix - - n - 0 bounce
verify unix - - n - 1 verify
flush unix n - n 1000? 0 flush
proxymap unix - - n - - proxymap
proxywrite unix - - n - 1 proxymap
smtp unix - - n - - smtp
relay unix - - n - - smtp
showq unix n - n - - showq
error unix - - n - - error
retry unix - - n - - error
discard unix - - n - - discard
local unix - n n - - local
virtual unix - n n - - virtual
lmtp unix - - n - - lmtp
anvil unix - - n - 1 anvil
scache unix - - n - 1 scache
""",
    )

    virtual = []
    vmailbox = []
    sender_logins = []
    for mailbox in CONFIG["mailboxes"]:
        vmailbox.append(f"{mailbox['login']} OK")
        for address in addresses(mailbox):
            virtual.append(f"{address} {destinations(mailbox)}")
            sender_logins.append(f"{address} {mailbox['login']}")
        for domain in mailbox.get("subdomains", []):
            virtual.append(f"@{domain} {destinations(mailbox)}")
            sender_logins.append(f"@{domain} {mailbox['login']}")
    covered_domains = {
        domain for mailbox in CONFIG["mailboxes"] for domain in mailbox.get("subdomains", [])
    }
    for domain in CONFIG["domains"]:
        if domain not in covered_domains:
            virtual.append(f"@{domain} {CONFIG['fallback'].replace('@', '+unknown@', 1)}")

    for name, content in {
        "virtual": virtual,
        "vmailbox": vmailbox,
        "sender_logins": sender_logins,
    }.items():
        write(f"/etc/postfix/{name}", "\n".join(content) + "\n")
        subprocess.run(["postmap", f"lmdb:/etc/postfix/{name}"], check=True)

    soverin_password = os.environ.get("MAIL_SOVERIN_PASSWORD", "disabled")
    write(
        "/etc/postfix/sasl_passwd",
        f"[{relay_host}]:{relay_port} {CONFIG['fallback']}:{soverin_password}\n",
        0o600,
    )
    subprocess.run(["postmap", "lmdb:/etc/postfix/sasl_passwd"], check=True)
    write(
        "/etc/postfix/submission_header_checks",
        r"/^Received: from .* by mail\.xs4some\.nl \(Postfix\) with ESMTPSA/ IGNORE"
        "\n",
    )


def configure_rspamd() -> None:
    write(
        "/etc/unbound/unbound.conf",
        """server:
  interface: 127.0.0.1
  port: 5353
  access-control: 127.0.0.0/8 allow
  do-ip6: no
  hide-identity: yes
  hide-version: yes
  prefetch: yes
  username: unbound
  directory: /etc/unbound
  chroot: ""
""",
    )
    write(
        "/etc/rspamd/local.d/actions.conf",
        """reject = 1000;
add_header = 6;
greylist = null;
""",
    )
    write(
        "/etc/rspamd/local.d/options.inc",
        """dns {
  nameserver = ["127.0.0.1:5353"];
}
""",
    )
    write(
        "/etc/rspamd/local.d/milter_headers.conf",
        """use = ["authentication-results", "x-spamd-result", "x-spam-level", "x-spam-status"];
extended_spam_headers = true;
""",
    )


def configure_getmail() -> None:
    if os.environ.get("MAIL_FETCH_ENABLED", "false").lower() != "true":
        return
    password = required_env("MAIL_SOVERIN_PASSWORD")
    write(
        "/var/lib/getmail/getmailrc",
        f"""[retriever]
type = SimpleIMAPSSLRetriever
server = {os.environ.get("MAIL_FETCH_HOST", "imap.soverin.net")}
port = 993
username = {CONFIG['fallback']}
password = {password}
mailboxes = ("INBOX",)

[destination]
type = MDA_external
path = /usr/local/libexec/mail-route
arguments = ("%(sender)",)
unixfrom = false

[options]
read_all = false
delete = false
delivered_to = false
received = false
message_log = /var/log/getmail.log
""",
        0o600,
    )


def prepare_data() -> None:
    VMAIL_ROOT.mkdir(parents=True, exist_ok=True)
    GETMAIL_ROOT.mkdir(parents=True, exist_ok=True)
    Path("/var/log/getmail.log").touch()
    subprocess.run(["chown", "-R", "vmail:vmail", VMAIL_ROOT, GETMAIL_ROOT], check=True)
    subprocess.run(["chown", "vmail:vmail", "/var/log/getmail.log"], check=True)
    subprocess.run(["chown", "root:dovecot", "/etc/dovecot/users"], check=True)
    for mailbox in CONFIG["mailboxes"]:
        home = VMAIL_ROOT / mailbox["login"].split("@", 1)[1] / mailbox["login"].split("@", 1)[0]
        (home / "sieve").mkdir(parents=True, exist_ok=True)
    subprocess.run(["chown", "-R", "vmail:vmail", VMAIL_ROOT], check=True)


def main() -> None:
    generate_tls()
    configure_dovecot()
    configure_postfix()
    configure_rspamd()
    configure_getmail()
    prepare_data()
    subprocess.run(["sievec", "/etc/dovecot/sieve-before.sieve"], check=True)
    os.execvp(os.sys.argv[1], os.sys.argv[1:])


if __name__ == "__main__":
    main()
