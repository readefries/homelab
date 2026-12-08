#!/usr/bin/env python3
import imaplib
import os
import re
import sys
import time
from email.parser import BytesHeaderParser
from pathlib import Path


output = Path(sys.argv[1])
mail_root = Path(sys.argv[2])
host = os.environ.get("MAIL_FETCH_HOST", "imap.soverin.net")
port = int(os.environ.get("MAIL_FETCH_PORT", "993"))
username = os.environ.get("MAIL_FETCH_USER", "readefries@xs4some.nl")
password = os.environ["MAIL_SOVERIN_PASSWORD"]
timestamp = int(time.time())

local_message_ids = set()
for message_path in mail_root.rglob("*"):
    if not message_path.is_file() or message_path.name.startswith("."):
        continue
    try:
        with message_path.open("rb") as message_file:
            message_id = BytesHeaderParser().parse(
                message_file, headersonly=True
            ).get("Message-ID")
    except OSError:
        continue
    if message_id:
        local_message_ids.add(message_id.strip().lower())

with imaplib.IMAP4_SSL(host, port) as connection:
    connection.login(username, password)
    status, data = connection.select("INBOX", readonly=True)
    if status != "OK":
        raise SystemExit(f"Cannot select INBOX: {status}")

    uidvalidity = connection.response("UIDVALIDITY")
    if uidvalidity[0] != "UIDVALIDITY" or not uidvalidity[1]:
        raise SystemExit("Soverin did not return UIDVALIDITY")

    validity = uidvalidity[1][0].decode()
    status, data = connection.uid("search", None, "ALL")
    if status != "OK":
        raise SystemExit(f"Cannot list INBOX UIDs: {status}")

    uids = [uid.decode() for uid in data[0].split()]
    matched = []
    unmatched = []
    for uid in uids:
        status, fetch_data = connection.uid(
            "fetch",
            uid,
            "(BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)])",
        )
        if status != "OK":
            raise SystemExit(f"Cannot fetch headers for UID {uid}: {status}")
        message_id = None
        for part in fetch_data:
            if isinstance(part, tuple):
                message_id = BytesHeaderParser().parsebytes(part[1]).get("Message-ID")
                break
        if message_id and message_id.strip().lower() in local_message_ids:
            matched.append(uid)
        else:
            unmatched.append(uid)

output.write_text(
    "".join(f"{validity}/{uid}\0{timestamp}\n" for uid in matched),
    encoding="utf-8",
)

safe = re.sub(r"[/\\:;<>|]+", "-", f"oldmail-{host}-{port}-{username}")
print(
    f"{output.name} seeded with {len(matched)} restored UIDs for INBOX; "
    f"{len(unmatched)} unmatched UIDs will be fetched"
)
print(f"Expected getmail filename: {safe}-INBOX")
