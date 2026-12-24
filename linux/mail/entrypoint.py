#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
from pathlib import Path


CONFIG = json.loads(Path("/etc/mail-recovery/mailboxes.json").read_text())
VMAIL_ROOT = Path("/var/mail/vhosts")
GETMAIL_ROOT = Path("/var/lib/getmail")
TLS_ROOT = Path("/etc/mail-recovery/tls")
CONFIG_ROOT = Path(os.environ.get("MAIL_CONFIG_ROOT", "/etc"))
DOVECOT_ROOT = CONFIG_ROOT / "dovecot"
POSTFIX_ROOT = CONFIG_ROOT / "postfix"
UNBOUND_ROOT = CONFIG_ROOT / "unbound"
# Rspamd's Bayes store. Socket only: the container shares the host's network.
REDIS_RUN = Path("/run/mail-redis")
REDIS_DATA = Path("/var/lib/rspamd/redis")


def write(path: str, content: str, mode: int = 0o644) -> None:
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content)
    target.chmod(mode)


def addresses(mailbox: dict) -> list[str]:
    return [mailbox["login"], *mailbox.get("aliases", [])]


def destinations(mailbox: dict) -> str:
    return ", ".join([mailbox["login"], *mailbox.get("copy_to", [])])


def blocked_senders_sieve() -> str:
    """Per mailbox: these domains (and subdomains) always go to Junk.

    In Sieve rather than mail-route, so redirected mail is covered too.
    """
    rules = []
    for mailbox in CONFIG["mailboxes"]:
        domains = mailbox.get("blocked_senders", [])
        if domains:
            patterns = json.dumps([p for d in domains for p in (d, f"*.{d}")])
            rules.append(
                f"""if allof (
  envelope :is "to" "{mailbox['login']}",
  address :domain :matches "from" {patterns}
) {{
  fileinto :create "Junk";
  stop;
}}
"""
            )
    return "".join(rules)


def required_env(name: str) -> str:
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit(f"Required environment variable {name} is not set")
    return value


def prepare_runtime() -> None:
    if CONFIG_ROOT == Path("/etc"):
        return

    shutil.copytree(
        "/usr/share/mail-runtime/defaults/dovecot",
        DOVECOT_ROOT,
        dirs_exist_ok=True,
    )
    shutil.copytree(
        "/usr/share/mail-runtime/defaults/postfix",
        POSTFIX_ROOT,
        dirs_exist_ok=True,
    )
    UNBOUND_ROOT.mkdir(parents=True, exist_ok=True)

    spool = Path("/var/spool/postfix")
    spool.chmod(0o755)
    subprocess.run(["chown", "root:root", spool], check=True)
    if not (spool / "private").exists():
        subprocess.run(
            [
                "cp",
                "-a",
                "/usr/share/mail-runtime/postfix-spool/.",
                str(spool),
            ],
            check=True,
        )

    for name in [
        "active",
        "bounce",
        "corrupt",
        "defer",
        "deferred",
        "flush",
        "hold",
        "incoming",
        "private",
        "saved",
        "trace",
    ]:
        directory = spool / name
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(0o700)
        subprocess.run(["chown", "-R", "postfix:root", directory], check=True)

    for name, mode in [("maildrop", 0o1730), ("public", 0o2710)]:
        directory = spool / name
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(mode)
        subprocess.run(["chown", "-R", "postfix:postdrop", directory], check=True)

    for directory, owner, mode in [
        (VMAIL_ROOT, "vmail:vmail", 0o755),
        (Path("/var/lib/postfix"), "postfix:postfix", 0o755),
        (Path("/var/lib/rspamd"), "_rspamd:_rspamd", 0o750),
        (Path("/var/log/rspamd"), "_rspamd:_rspamd", 0o750),
    ]:
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(mode)
        subprocess.run(["chown", owner, directory], check=True)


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


def hash_password(password: str) -> str:
    return subprocess.run(
        ["doveadm", "pw", "-s", "BLF-CRYPT", "-p", password],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def readonly_users() -> list[str]:
    """Extra logins that open an existing mailbox but cannot change it.

    The ACL plugin is switched on for these logins only. An unset password leaves
    the login out, so a missing secret does not stop the mail server.
    """
    users = []
    for mailbox in CONFIG["mailboxes"]:
        name, domain = mailbox["login"].split("@", 1)
        for reader in mailbox.get("readonly_logins", []):
            password = os.environ.get(reader["password_env"], "")
            if not password:
                print(f"{reader['login']}: {reader['password_env']} not set, login disabled")
                continue
            fields = " ".join(
                [
                    "userdb_uid=vmail",
                    "userdb_gid=vmail",
                    f"userdb_home={VMAIL_ROOT}/{domain}/{name}",
                    "userdb_mail_plugins=acl",
                    f"userdb_acl=vfile:{DOVECOT_ROOT}/readonly.acl",
                ]
            )
            users.append(f"{reader['login']}:{hash_password(password)}::::::{fields}")
    return users


def configure_dovecot() -> None:
    users = [
        f"{mailbox['login']}:{hash_password(required_env(mailbox['password_env']))}"
        for mailbox in CONFIG["mailboxes"]
    ]

    write(str(DOVECOT_ROOT / "users"), "\n".join(users) + "\n", 0o640)
    write(
        str(DOVECOT_ROOT / "users-readonly"),
        "".join(f"{user}\n" for user in readonly_users()),
        0o640,
    )
    # l = list, r = read. No flags, inserts, deletes or new folders.
    write(str(DOVECOT_ROOT / "readonly.acl"), "* owner lr\n")
    write(
        str(DOVECOT_ROOT / "dovecot.conf"),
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
  args = scheme=BLF-CRYPT username_format=%Lu {DOVECOT_ROOT}/users
}}
# Read-only logins exist for IMAP alone: no submission, no ManageSieve.
protocol imap {{
  passdb {{
    driver = passwd-file
    args = scheme=BLF-CRYPT username_format=%Lu {DOVECOT_ROOT}/users-readonly
  }}
}}
# Uses the userdb_* fields of the read-only logins; others fall through to static.
userdb {{
  driver = prefetch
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
    autoexpunge = 30d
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
  # Left over from Soverin; new spam goes to Junk.
  mailbox Spam {{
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
  # Run as vmail (all mailboxes are uid 5000) with postdrop as a real supplementary
  # group: sieve redirects/vacation inject via postdrop, whose setgid
  # no-new-privileges disables. As root, LMTP only seteuid()s per recipient and
  # never applies mail_access_groups.
  user = vmail
  extra_groups = postdrop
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
  # Inject sieve redirects/vacation with the runtime Postfix config.
  sendmail_path = /usr/sbin/sendmail -C {POSTFIX_ROOT}
}}
protocol imap {{
  mail_max_userip_connections = 30
  mail_plugins = $mail_plugins imap_sieve
}}
plugin {{
  sieve = file:~/sieve;active=~/.dovecot.sieve
  sieve_before = {DOVECOT_ROOT}/sieve-before.sieve

  # Moving mail into Junk trains Rspamd's Bayes filter as spam, moving it out
  # (except to Trash) as ham. Only IMAP clients trigger this, not deliveries.
  sieve_plugins = sieve_imapsieve sieve_extprograms
  sieve_global_extensions = +vnd.dovecot.pipe +vnd.dovecot.environment
  sieve_pipe_bin_dir = /usr/local/libexec/mail-sieve
  imapsieve_mailbox1_name = Junk
  imapsieve_mailbox1_causes = COPY APPEND
  imapsieve_mailbox1_before = file:{DOVECOT_ROOT}/learn-spam.sieve
  imapsieve_mailbox2_name = *
  imapsieve_mailbox2_from = Junk
  imapsieve_mailbox2_causes = COPY
  imapsieve_mailbox2_before = file:{DOVECOT_ROOT}/learn-ham.sieve
}}
log_path = /dev/stderr
""",
    )
    write(
        str(DOVECOT_ROOT / "sieve-before.sieve"),
        """require ["fileinto", "mailbox", "envelope"];
if header :is "X-Spam" "Yes" {
  fileinto :create "Junk";
  stop;
}
"""
        + blocked_senders_sieve(),
    )
    write(
        str(DOVECOT_ROOT / "learn-spam.sieve"),
        """require ["vnd.dovecot.pipe", "copy"];
pipe :copy "rspamd-learn" ["spam"];
""",
    )
    write(
        str(DOVECOT_ROOT / "learn-ham.sieve"),
        """require ["vnd.dovecot.pipe", "copy", "imapsieve", "environment", "variables"];
if environment :matches "imap.mailbox" "*" {
  set "mailbox" "${1}";
}
if string :is "${mailbox}" ["Trash", "Junk"] {
  stop;
}
pipe :copy "rspamd-learn" ["ham"];
""",
    )


def configure_postfix() -> None:
    domains = " ".join(CONFIG["domains"])
    relay_host = os.environ.get("MAIL_RELAY_HOST", "smtp.soverin.net")
    relay_port = os.environ.get("MAIL_RELAY_PORT", "587")
    write(
        str(POSTFIX_ROOT / "main.cf"),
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
smtp_sasl_password_maps = lmdb:{POSTFIX_ROOT}/sasl_passwd
smtp_sasl_security_options = noanonymous
smtp_sasl_tls_security_options = noanonymous
smtp_tls_security_level = secure
smtp_tls_CAfile = /etc/ssl/certs/ca-certificates.crt
virtual_mailbox_domains = {domains}
virtual_mailbox_maps = lmdb:{POSTFIX_ROOT}/vmailbox
virtual_alias_maps = lmdb:{POSTFIX_ROOT}/virtual
virtual_transport = lmtp:unix:private/dovecot-lmtp
recipient_delimiter = +
smtpd_sender_login_maps = lmdb:{POSTFIX_ROOT}/sender_logins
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
header_checks = regexp:{POSTFIX_ROOT}/submission_header_checks
# 100 MiB. Inbound only in practice: the Soverin relay advertises SIZE 52428800
# (50 MiB), so larger outgoing mail bounces there. Delivery is LMTP, so the
# mailbox/virtual limits are unused; 0 keeps them from undercutting this one.
message_size_limit = 104857600
mailbox_size_limit = 0
virtual_mailbox_limit = 0
alias_maps =
alias_database =
# `postfix start-fg` (not PID 1) runs `master -s`, which keeps only stdout open:
# postlogd's /dev/stderr went to /dev/null, so only postfix-script lines arrived.
maillog_file_prefixes = /dev/stdout
maillog_file = /dev/stdout
""",
    )

    write(
        str(POSTFIX_ROOT / "master.cf"),
        """smtp inet n - n - - smtpd
  -o smtpd_sasl_auth_enable=no
  -o smtpd_milters=inet:127.0.0.1:11332
  -o smtpd_client_restrictions=
  -o smtpd_relay_restrictions=reject_unauth_destination
  -o smtpd_recipient_restrictions=reject_non_fqdn_recipient,reject_unknown_recipient_domain,reject_unauth_destination
  -o smtpd_tls_security_level=may
  -o smtpd_tls_received_header=yes
submission inet n - n - - smtpd
  -o syslog_name=postfix/submission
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
postlog unix-dgram n - n - 1 postlogd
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
        write(str(POSTFIX_ROOT / name), "\n".join(content) + "\n")
        subprocess.run(
            ["postmap", "-c", str(POSTFIX_ROOT), f"lmdb:{POSTFIX_ROOT / name}"],
            check=True,
        )

    soverin_password = os.environ.get("MAIL_SOVERIN_PASSWORD", "disabled")
    write(
        str(POSTFIX_ROOT / "sasl_passwd"),
        f"[{relay_host}]:{relay_port} {CONFIG['fallback']}:{soverin_password}\n",
        0o600,
    )
    subprocess.run(
        ["postmap", "-c", str(POSTFIX_ROOT), f"lmdb:{POSTFIX_ROOT / 'sasl_passwd'}"],
        check=True,
    )
    write(
        str(POSTFIX_ROOT / "submission_header_checks"),
        r"/^Received: from .* by mail\.xs4some\.nl \(Postfix\) with ESMTPSA/ IGNORE"
        "\n",
    )


def configure_rspamd() -> None:
    write(
        str(UNBOUND_ROOT / "unbound.conf"),
        f"""server:
  interface: 127.0.0.1
  port: 5353
  access-control: 127.0.0.0/8 allow
  do-ip6: no
  hide-identity: yes
  hide-version: yes
  prefetch: yes
  username: unbound
  directory: {UNBOUND_ROOT}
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
    # Redis is set for Bayes alone: a global redis.conf would also switch on
    # greylisting, ratelimits and history. Bayes only starts scoring after 200
    # learned messages of each kind. No autolearn: Rspamd's own score is too far off
    # here (a hospital appointment got 12.6), it would teach Bayes its mistakes.
    write(
        "/etc/rspamd/local.d/classifier-bayes.conf",
        f"""backend = "redis";
servers = "{REDIS_RUN}/redis.sock";
autolearn = false;
""",
    )
    write(
        str(REDIS_RUN / "redis.conf"),
        f"""port 0
unixsocket {REDIS_RUN}/redis.sock
unixsocketperm 700
dir {REDIS_DATA}
dbfilename bayes.rdb
save 300 1
maxmemory 128mb
maxmemory-policy volatile-ttl
daemonize no
logfile ""
""",
    )
    for directory in (REDIS_RUN, REDIS_DATA):
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(0o750)
        subprocess.run(["chown", "-R", "_rspamd:_rspamd", directory], check=True)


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
    for name in ("users", "users-readonly"):
        subprocess.run(["chown", "root:dovecot", DOVECOT_ROOT / name], check=True)
    for mailbox in CONFIG["mailboxes"]:
        home = VMAIL_ROOT / mailbox["login"].split("@", 1)[1] / mailbox["login"].split("@", 1)[0]
        (home / "sieve").mkdir(parents=True, exist_ok=True)
    subprocess.run(["chown", "-R", "vmail:vmail", VMAIL_ROOT], check=True)


def main() -> None:
    prepare_runtime()
    generate_tls()
    configure_dovecot()
    configure_postfix()
    configure_rspamd()
    configure_getmail()
    prepare_data()
    for script in ("sieve-before", "learn-spam", "learn-ham"):
        subprocess.run(
            [
                "sievec",
                "-c",
                DOVECOT_ROOT / "dovecot.conf",
                DOVECOT_ROOT / f"{script}.sieve",
            ],
            check=True,
        )
    os.execvp(os.sys.argv[1], os.sys.argv[1:])


if __name__ == "__main__":
    main()
