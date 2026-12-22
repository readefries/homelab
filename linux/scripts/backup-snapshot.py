#!/usr/bin/env python3
import shutil
import sqlite3
import sys
from pathlib import Path


workspace = Path("/workspace")
output = Path(sys.argv[1])
output.mkdir(parents=True, exist_ok=True)

directories = {
    "mail": workspace / "data/mail",
    "caldav": workspace / "data/radicale",
    "pocket_id": workspace / "data/pocket-id",
    "vaultwarden": workspace / "data/vaultwarden",
    "metrics_grafana": workspace / "data/grafana",
    "unifi": workspace / "data/unifi-data/backup/autobackup",
}

selected = sys.argv[2:] or list(directories)
unknown = set(selected) - set(directories)
if unknown:
    raise SystemExit(f"Unknown backup service(s): {', '.join(sorted(unknown))}")


def copy_service(name: str, source: Path) -> None:
    destination = output / name
    if not source.is_dir():
        raise SystemExit(f"Missing source directory for {name}: {source}")
    shutil.copytree(source, destination)
    if name == "mail":
        getmail = workspace / "data/getmail"
        if not getmail.is_dir():
            raise SystemExit(f"Missing getmail state directory: {getmail}")
        shutil.copytree(getmail, destination / ".getmail-state")
    if name == "caldav":
        sync_state = workspace / "data/vdirsyncer/status"
        if sync_state.is_dir():
            shutil.copytree(sync_state, destination / ".vdirsyncer-state")

    for database in destination.glob("*.db"):
        if database.read_bytes()[:15] != b"SQLite format 3":
            continue
        if database.name.endswith(".sqlite3"):
            continue
        folded = destination / f".{database.name}.backup"
        with sqlite3.connect(database) as source_db, sqlite3.connect(folded) as target_db:
            source_db.backup(target_db)
        folded.replace(database)
        Path(f"{database}-wal").unlink(missing_ok=True)
        Path(f"{database}-shm").unlink(missing_ok=True)

    for database in destination.glob("*.sqlite3"):
        folded = destination / f".{database.name}.backup"
        with sqlite3.connect(database) as source_db, sqlite3.connect(folded) as target_db:
            source_db.backup(target_db)
        folded.replace(database)
        Path(f"{database}-wal").unlink(missing_ok=True)
        Path(f"{database}-shm").unlink(missing_ok=True)


for service in selected:
    copy_service(service, directories[service])
