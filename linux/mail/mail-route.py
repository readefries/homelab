#!/usr/bin/env python3
"""getmail's delivery command: pick the mailbox, judge spam, inject.

Soverin's spam level decides: SPAM_LEVEL stars or more is spam, unless the mailbox
knows the sender (known-senders) and DMARC passes. Rspamd's score is only recorded:
measured on real mail (2026-12-22) it caught 0 of 12 spam messages and flagged 4 of
216 good ones, where this rule caught 11 of 12 and flagged none of 2109.

Fetched mail enters Postfix through sendmail, so the port 25 milter never sees it.
Scanning here instead of with non_smtpd_milters lets Rspamd judge the server that
delivered to Soverin (SPF, blocklists) rather than localhost.

Write nothing to stderr on success: getmail treats that as a failed delivery.
"""
import ipaddress
import json
import os
import re
import runpy
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from email.parser import BytesHeaderParser
from email.utils import getaddresses
from pathlib import Path


CONFIG = json.loads(Path("/etc/mail-recovery/mailboxes.json").read_text())
OUR_DOMAINS = set(CONFIG["domains"])
RSPAMD_URL = "http://127.0.0.1:11333/checkv2"
SPAM_LEVEL = 5
KNOWN_SENDERS = Path("/var/lib/getmail/known-senders.json")
PROVIDER = re.compile(r"(?:^|[\s(.@])soverin\.(?:net|com|nl)\b", re.IGNORECASE)


def ours(address: str) -> bool:
    return address.rpartition("@")[2].lower() in OUR_DOMAINS


def header_addresses(headers, *names: str) -> list[str]:
    values = []
    for name in names:
        values.extend(headers.get_all(name, []))
    return [address.strip().lower() for _, address in getaddresses(values)]


def envelope_recipient(headers) -> str:
    """The address Soverin accepted the message for, or "" when it didn't note one.

    Soverin keeps all our addresses in one mailbox, so mail forwarded from elsewhere (To is
    the other address) or sent as Bcc has the real one only here. The first header by
    mx.soverin.net is Soverin's own; anything below it is written by the sender.
    """
    for received in headers.get_all("Received", []):
        if not re.search(r"\sby\s+mx\.soverin\.net\s", received):
            continue
        match = re.search(r"\sfor\s+<([^<>\s]+@[^<>\s]+)>\s*;[^;]*$", received)
        if match and ours(match.group(1)):
            return match.group(1).lower()
        return ""
    return ""


def pick_recipient(headers) -> str:
    delivered = [address for address in header_addresses(headers, "Delivered-To") if ours(address)]
    recipient = delivered[-1] if delivered else CONFIG["fallback"]
    if recipient != CONFIG["fallback"]:
        return recipient
    envelope = envelope_recipient(headers)
    if envelope:
        return envelope

    header_recipients = [
        address
        for address in header_addresses(headers, "To", "Cc")
        if "@" in address and ours(address)
    ]
    if CONFIG["fallback"] in header_recipients:
        return recipient
    others = [address for address in header_recipients if address != CONFIG["fallback"]]
    if others:
        return others[0]

    match = re.search(
        r"(?:^|[+-])([A-Za-z0-9._%]+)=([A-Za-z0-9.-]+)@",
        headers.get("Return-Path", ""),
    )
    if match and match.group(2).lower() in OUR_DOMAINS:
        return f"{match.group(1)}@{match.group(2).lower()}"
    return recipient


def sending_server(headers) -> dict[str, str]:
    """The server that handed the message to Soverin, from the Received headers.

    Newest first; skips Soverin's own hops and private addresses. Everything below
    the first outside hop is written by the sender and can't be trusted.
    """
    for received in headers.get_all("Received", []):
        match = re.match(r"\s*from\s+(\S+)(.*?)(?:\sby\s|$)", received, re.DOTALL)
        if not match:
            continue
        helo, details = match.groups()
        if PROVIDER.search(f" {helo} {details}"):
            continue
        for candidate in re.findall(r"\[(?:IPv6:)?([0-9A-Fa-f:.]+)\]", f"{helo} {details}"):
            try:
                address = ipaddress.ip_address(candidate)
            except ValueError:
                continue
            if address.is_global:
                server = {"IP": str(address), "Helo": helo.strip("[]")}
                hostname = reverse_name(details, str(address))
                if hostname:
                    server["Hostname"] = hostname
                return server
    return {}


def reverse_name(details: str, address: str) -> str:
    """Reverse DNS name: as Soverin noted it, else looked up.

    Without one Rspamd adds 2.5 points (HFILTER_HOSTNAME_UNKNOWN) to every mail.
    """
    match = re.search(r"\(([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)\.?\s+\[", details)
    if match:
        return match.group(1)
    try:
        return socket.gethostbyaddr(address)[0]
    except OSError:
        return ""


def mailboxes_for(recipient: str) -> list[str]:
    """The logins Postfix will deliver to (aliases, subdomains, copies, catch-all)."""
    local, _, domain = recipient.partition("@")
    address = f"{local.partition('+')[0]}@{domain}"
    for mailbox in CONFIG["mailboxes"]:
        if address in (mailbox["login"], *mailbox.get("aliases", [])) or domain in mailbox.get(
            "subdomains", []
        ):
            return [mailbox["login"], *mailbox.get("copy_to", [])]
    return [CONFIG["fallback"]]


def known_sender(headers, recipient: str) -> bool:
    """Has a receiving mailbox kept mail from, or written to, this DMARC-verified sender?"""
    # Soverin prepends its verdict, so only the first header is Soverin's own.
    results = " ".join((headers.get("Authentication-Results") or "").split())
    if not re.match(r"mx\.soverin\.net;", results) or not re.search(r";\s*dmarc=pass\b", results):
        return False
    senders = header_addresses(headers, "From")
    if len(senders) != 1:
        return False
    try:
        known = json.loads(KNOWN_SENDERS.read_text())
        sender_key = runpy.run_path("/usr/local/libexec/known-senders")["sender_key"]
    except (OSError, ValueError) as error:
        # Without the list good mail could go to Junk; let everything through.
        print(f"mail-route: no known senders: {error!r}")
        return True
    key = sender_key(senders[0])
    return any(key in known.get(login, []) for login in mailboxes_for(recipient))


def verdict(headers, recipient: str) -> list[str]:
    level = max((v.count("*") for v in headers.get_all("X-Soverin-Spam-Level", [])), default=0)
    if level < SPAM_LEVEL:
        return [f"X-Spam-Reason: level={level}"]
    if known_sender(headers, recipient):
        return [f"X-Spam-Reason: level={level}, known sender"]
    return ["X-Spam: Yes", f"X-Spam-Reason: level={level}, unknown sender"]


def scan(message: bytes, headers, sender: str, recipient: str) -> bytes:
    """Return the headers to prepend. Never raises: mail is delivered regardless."""
    try:
        lines = verdict(headers, recipient)
    except Exception as error:  # noqa: BLE001
        print(f"mail-route: no verdict: {error!r}")
        lines = []
    try:
        server = sending_server(headers)
        request = urllib.request.Request(
            RSPAMD_URL,
            data=message,
            headers={"From": sender, "Rcpt": recipient, **server},
        )
        for attempt in range(5):
            try:
                with urllib.request.urlopen(request, timeout=30) as response:
                    result = json.load(response)
                break
            except urllib.error.URLError as error:
                # Refused: Rspamd is still starting (getmail fetches at boot).
                if attempt == 4 or not isinstance(error.reason, ConnectionRefusedError):
                    raise
                time.sleep(2)

        lines.append(
            f"X-Rspamd-Score: {result['score']:.2f}"
            f" client={server.get('IP', 'unknown')}"
        )
        lines += [
            f"\t{name}({symbol.get('score', 0):.2f})"
            for name, symbol in sorted(result.get("symbols", {}).items())
        ]
    except Exception as error:  # noqa: BLE001 - never lose mail over the filter
        print(f"mail-route: not scanned: {error!r}")
        lines.append("X-Rspamd-Score: not scanned")
    newline = "\r\n" if message.partition(b"\n")[0].endswith(b"\r") else "\n"
    return "".join(line + newline for line in lines).encode("ascii", "replace")


def main() -> int:
    sender = os.sys.argv[1] if len(os.sys.argv) > 1 else ""
    if sender in ("<>", "MAILER-DAEMON"):
        sender = ""
    message = os.sys.stdin.buffer.read()
    headers = BytesHeaderParser().parsebytes(message)
    recipient = pick_recipient(headers)
    message = scan(message, headers, sender, recipient) + message
    result = subprocess.run(
        # Use the runtime config, not /etc/postfix (its old 10 MB size limit
        # rejected larger fetched messages with "File too large"; the image
        # default now matches, but the runtime config stays the one source).
        ["/usr/sbin/sendmail", "-C", "/run/mail-config/postfix", "-i", "-f", sender, "--", recipient],
        input=message,
    )
    print(f"mail-route: {recipient}", file=sys.stderr if result.returncode else sys.stdout)
    return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
