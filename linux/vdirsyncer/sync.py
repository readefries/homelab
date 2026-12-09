#!/usr/bin/env python3
import os
import shlex
import subprocess
import time
from pathlib import Path


CONFIG = os.environ.get("VDIRSYNCER_CONFIG", "/config/config")
STATE_HEALTHY = Path("/state/healthy")
HOOMCTRL_ENV = Path("/config/hoomctrl.env")
VERBOSITY = os.environ.get("VDIRSYNCER_VERBOSITY", "WARNING")


def pair_names(name: str) -> list[str]:
    return [value for value in shlex.split(os.environ.get(name, ""))]


def run(command: list[str], label: str, environment: dict[str, str] | None = None) -> bool:
    print(f"vdirsyncer-runner: starting {label}: {' '.join(command)}", flush=True)
    try:
        result = subprocess.run(
            command,
            check=False,
            env=environment,
            stdin=subprocess.DEVNULL,
        )
    except OSError as error:
        print(f"vdirsyncer-runner: {label} failed to start: {error}", flush=True)
        return False
    if result.returncode:
        print(
            f"vdirsyncer-runner: {label} exited with {result.returncode}",
            flush=True,
        )
        return False
    print(f"vdirsyncer-runner: completed {label}", flush=True)
    return True


def discover(pair: str) -> bool:
    return run(
        ["vdirsyncer", "-c", CONFIG, "discover", pair],
        f"discover {pair}",
    )


def sync(pair: str) -> bool:
    return run(
        ["vdirsyncer", "-c", CONFIG, "-v", VERBOSITY, "sync", pair],
        f"sync {pair}",
    )


def sync_group(pairs: list[str], label: str) -> bool:
    succeeded = True
    for pair in pairs:
        if not sync(pair):
            succeeded = False
    if pairs and succeeded:
        STATE_HEALTHY.touch()
    return succeeded


def hoomctrl_environment() -> dict[str, str] | None:
    if not HOOMCTRL_ENV.is_file():
        return None
    environment = os.environ.copy()
    for line in HOOMCTRL_ENV.read_text().splitlines():
        if not line or line.startswith("#") or "=" not in line:
            continue
        name, value = line.split("=", 1)
        environment[name] = value
    return environment


def sync_hoomctrl() -> bool:
    environment = hoomctrl_environment()
    if environment is None:
        return True
    return run(
        ["/usr/local/bin/hoomctrl-feed"],
        "HomeCtrl feed",
        environment,
    )


def main() -> int:
    feed_pairs = pair_names("VDIRSYNCER_FEED_PAIRS")
    relay_pairs = pair_names("VDIRSYNCER_RELAY_PAIRS")
    pairs = feed_pairs + relay_pairs
    if not pairs:
        raise SystemExit("No vdirsyncer pairs configured")

    discovery_ok = True
    for pair in pairs:
        if not discover(pair):
            discovery_ok = False

    if os.environ.get("VDIRSYNCER_DISCOVER_ONLY", "false").lower() == "true":
        return 0 if discovery_ok else 1

    relay_interval = int(os.environ.get("VDIRSYNCER_RELAY_INTERVAL", "600"))
    feed_interval = int(os.environ.get("VDIRSYNCER_FEED_INTERVAL", "3600"))
    next_relay = 0.0
    next_feed = 0.0
    next_hoomctrl = 0.0

    while True:
        now = time.monotonic()
        if relay_pairs and now >= next_relay:
            sync_group(relay_pairs, "Soverin relays")
            next_relay = time.monotonic() + relay_interval
        if feed_pairs and now >= next_feed:
            sync_group(feed_pairs, "calendar feeds")
            next_feed = time.monotonic() + feed_interval
        if HOOMCTRL_ENV.is_file() and now >= next_hoomctrl:
            sync_hoomctrl()
            next_hoomctrl = time.monotonic() + feed_interval

        if os.environ.get("VDIRSYNCER_ONESHOT", "false").lower() == "true":
            return 0 if STATE_HEALTHY.exists() else 1
        time.sleep(30)


if __name__ == "__main__":
    raise SystemExit(main())
