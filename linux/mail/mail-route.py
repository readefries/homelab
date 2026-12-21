#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
from email.parser import BytesHeaderParser
from email.utils import getaddresses
from pathlib import Path


CONFIG = json.loads(Path("/etc/mail-recovery/mailboxes.json").read_text())
OUR_DOMAINS = set(CONFIG["domains"])


def ours(address: str) -> bool:
    return address.rpartition("@")[2].lower() in OUR_DOMAINS


def header_addresses(headers, *names: str) -> list[str]:
    values = []
    for name in names:
        values.extend(headers.get_all(name, []))
    return [address.strip().lower() for _, address in getaddresses(values)]


def pick_recipient(headers) -> str:
    delivered = [address for address in header_addresses(headers, "Delivered-To") if ours(address)]
    recipient = delivered[-1] if delivered else CONFIG["fallback"]
    if recipient != CONFIG["fallback"]:
        return recipient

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


def main() -> int:
    sender = os.sys.argv[1] if len(os.sys.argv) > 1 else ""
    if sender in ("<>", "MAILER-DAEMON"):
        sender = ""
    message = os.sys.stdin.buffer.read()
    recipient = pick_recipient(BytesHeaderParser().parsebytes(message))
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
