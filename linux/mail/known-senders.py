#!/usr/bin/env python3
"""List the senders each mailbox knows: kept mail (From) and sent mail (To, Cc).

mail-route exempts them from Soverin's spam level when DMARC passes. Runs as vmail
from fetch-mail; reads headers only and writes one JSON file.
"""
import json
import os
import sys
from email.parser import BytesHeaderParser
from email.utils import getaddresses
from pathlib import Path

VMAIL_ROOT = Path("/var/mail/vhosts")
OUTPUT = Path("/var/lib/getmail/known-senders.json")
# Nothing in these says the owner wanted the mail.
SKIPPED = {".Junk", ".Spam", ".Trash", ".Unknown", ".Drafts"}
SENT = {".Sent"}
# Country codes that sell names one level down (example.co.uk, example.org.br).
SECOND_LEVEL = {"ac", "co", "com", "edu", "gob", "gov", "gv", "ltd", "mil", "ne", "net", "or", "org"}
# Anyone can get a name under these, so the whole host counts.
HOSTING = {"firebaseapp.com", "web.app", "awsapps.com", "github.io", "herokuapp.com", "onmicrosoft.com"}
# Anyone can have an address here, so only the full address counts as known.
SHARED = {
    "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "hotmail.nl", "live.nl",
    "live.com", "msn.com", "yahoo.com", "icloud.com", "me.com", "proton.me",
    "protonmail.com", "gmx.net", "gmx.de", "ziggo.nl", "kpnmail.nl", "planet.nl",
    "hetnet.nl", "home.nl", "upcmail.nl", "xs4all.nl", "soverin.net",
}


def sender_key(address: str) -> str:
    """The organisation's domain, or the whole address at a shared provider."""
    address = address.strip().lower()
    labels = address.rpartition("@")[2].strip(".").split(".")
    two_level = len(labels[-1]) == 2 and len(labels) > 2 and labels[-2] in SECOND_LEVEL
    domain = ".".join(labels[-3 if two_level else -2:])
    if domain in HOSTING:
        return ".".join(labels)
    return address if domain in SHARED else domain


def known(maildir: Path) -> set[str]:
    keys = set()
    folders = [maildir, *(path for path in maildir.glob(".*") if path.is_dir())]
    for folder in folders:
        if folder.name in SKIPPED:
            continue
        names = ("To", "Cc") if folder.name in SENT else ("From",)
        for message in [*folder.glob("cur/*"), *folder.glob("new/*")]:
            try:
                with message.open("rb") as file:
                    headers = BytesHeaderParser().parsebytes(file.read(65536))
            except OSError:  # moved by a client meanwhile
                continue
            values = [str(v) for name in names for v in headers.get_all(name, [])]
            keys.update(sender_key(a) for _, a in getaddresses(values) if "@" in a)
    return keys


def main() -> None:
    result = {}
    for maildir in VMAIL_ROOT.glob("*/*/Maildir"):
        login = f"{maildir.parent.name}@{maildir.parent.parent.name}"
        result[login] = sorted(known(maildir))
    temporary = OUTPUT.with_suffix(".tmp")
    temporary.write_text(json.dumps(result))
    temporary.chmod(0o600)
    os.replace(temporary, OUTPUT)


if __name__ == "__main__":
    sys.exit(main())
