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
    # The Immich media location. thumbs/, encoded-video/ and upload/ are regenerable
    # from the originals (and dominate the file count), so they are excluded — same
    # reasoning as the old FreeBSD jail-sync.sh excludes. Immich's own nightly
    # database dump (backups/*.sql.gz) lives under this tree and IS captured; a
    # filesystem copy of postgres itself is not a valid restore, so pgdata is
    # deliberately not part of this service.
    "immich": workspace / "data/immich",
}

# Regenerable Immich subtrees: thumbs/, encoded-video/ and upload/ hold almost all
# of the FILE count but are recreated from the originals — so their contents are
# skipped. Their `.immich` marker files must be kept, though: Immich's
# StorageService refuses to start ("system-integrity folder checks") when a folder
# it expects is missing entirely, which a restore would otherwise cause.
_immich_root = workspace / "data/immich"
_immich_regenerable = {"thumbs", "encoded-video", "upload"}


def immich_ignore(directory, names):
    path = Path(directory)
    if path == _immich_root:
        return []
    if path.parent == _immich_root and path.name in _immich_regenerable:
        return [name for name in names if name != ".immich"]
    return []
selected = sys.argv[2:] or list(directories)
unknown = set(selected) - set(directories)
if unknown:
    raise SystemExit(f"Unknown backup service(s): {', '.join(sorted(unknown))}")


def copy_service(name: str, source: Path) -> None:
    destination = output / name
    if not source.is_dir():
        raise SystemExit(f"Missing source directory for {name}: {source}")
    ignore = immich_ignore if name == "immich" else None
    shutil.copytree(source, destination, ignore=ignore)
    if name == "immich":
        for folder in ("library", "thumbs", "encoded-video", "upload", "profile", "backups"):
            marker = destination / folder / ".immich"
            marker.parent.mkdir(parents=True, exist_ok=True)
            marker.touch(exist_ok=True)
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
