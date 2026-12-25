#!/usr/bin/env python3
"""Unattended container image updates for the Quadlet stack.

Two mechanisms, one lock, one report channel (ntfy), plus a check for the router:

  auto-update  Run by podman-auto-update.service (daily). Wraps
               `podman auto-update`, which follows moving tags (caddy:2-alpine,
               mongo:8.0, grafana:13.3, ...) and rolls an update back when the
               container does not become healthy (Notify=healthy). Reports
               every container it updated, rolled back or failed on.

  track        Run by homelab-image-track.timer (weekly). For images whose
               registry has no tag that follows a whole major version, pick the
               highest tag that matches the image's pattern (the pattern fixes
               the major), write a Quadlet drop-in
               <container>.container.d/90-image-track.conf with Image=<new>,
               restart the unit and wait for it to become healthy. If it does
               not, restore the previous drop-in and restart again.

  reconcile    Run by Ansible on every deploy. The repo pin (linux_images) is
               the floor; a drop-in only survives while it is newer than the
               pin within the same pattern. Drop-ins the repo has caught up
               with are removed. Prints JSON: {"removed": [...], "drift": [...]}.

  status       Print pin, effective tag and drift per tracked container.

  router-check Run by homelab-router-images.timer (daily). Only reports: tells once
               per new release that an image the RB5009 runs (or that ours are built
               on) has a newer tag. The pins are router_container_images in
               ansible/group_vars/all/vars.yaml; the router itself isn't asked.

The configuration (pins and patterns) is rendered by Ansible from
roles/linux-edge/defaults/main.yaml into ~/.config/homelab/image-track.json.
"""

import argparse
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys

CONFIG = os.environ.get("IMAGE_TRACK_CONFIG") or os.path.expanduser("~/.config/homelab/image-track.json")
DROP_IN_NAME = "90-image-track.conf"


def load_config():
    with open(CONFIG, encoding="utf-8") as fh:
        return json.load(fh)


def lock():
    runtime = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    fh = open(os.path.join(runtime, "homelab-image-update.lock"), "w")
    fcntl.flock(fh, fcntl.LOCK_EX)
    return fh


def run(argv, check=True, timeout=None, input=None):
    return subprocess.run(argv, check=check, capture_output=True, text=True,
                          timeout=timeout, input=input)


def version(pattern, tag):
    m = re.fullmatch(pattern, tag)
    return tuple(int(g) for g in m.groups()) if m else None


def drop_in_path(cfg, container):
    return os.path.join(cfg["quadlet_dir"], f"{container}.container.d", DROP_IN_NAME)


def read_drop_in(cfg, container):
    """Return (image_repo, tag) from the drop-in, or None."""
    try:
        with open(drop_in_path(cfg, container), encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("Image="):
                    repo, _, tag = line.strip()[len("Image="):].rpartition(":")
                    return repo, tag
    except FileNotFoundError:
        pass
    return None


def write_drop_in(cfg, entry, tag):
    path = drop_in_path(cfg, entry["container"])
    os.makedirs(os.path.dirname(path), exist_ok=True)
    now = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        fh.write(
            f"# Written by image-update.py track on {now}; the repo pins {entry['pin']}.\n"
            f"# Bump linux_images.{entry['var']} in roles/linux-edge/defaults/main.yaml to\n"
            f"# {tag}; the next deploy then removes this file.\n"
            "[Container]\n"
            f"Image={entry['image']}:{tag}\n"
        )
    os.replace(path + ".tmp", path)


def remove_drop_in(cfg, container):
    path = drop_in_path(cfg, container)
    try:
        os.remove(path)
    except FileNotFoundError:
        return
    try:
        os.rmdir(os.path.dirname(path))
    except OSError:
        pass


def effective_tag(cfg, entry):
    d = read_drop_in(cfg, entry["container"])
    if d and d[0] == entry["image"] and version(entry["pattern"], d[1]):
        return d[1]
    return entry["pin"]


def drift_messages(cfg):
    out = []
    for e in cfg["images"]:
        eff = effective_tag(cfg, e)
        if eff != e["pin"]:
            out.append(f"{e['container']}: host runs {eff}, repo pins {e['pin']} "
                       f"(bump linux_images.{e['var']})")
    return out


def notify(cfg, title, lines, priority="default", tags="package"):
    """Print the message and send it to ntfy; True when ntfy accepted it."""
    body = "\n".join(lines)
    print(f"{title}\n{body}")
    topic = None
    try:
        with open(cfg["secrets_file"], encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("NTFY_TOPIC="):
                    topic = line.split("=", 1)[1].strip().strip("'\"")
    except OSError as exc:
        print(f"cannot read {cfg['secrets_file']}: {exc}", file=sys.stderr)
    if not topic:
        print("NTFY_TOPIC not set; notification printed only", file=sys.stderr)
        return False
    # curl -4: ntfy.sh rate-limits anonymous publishers per IPv6 /64, and the VPS
    # shares its /64 with other OVH customers (429 "daily message quota reached"
    # over IPv6 while IPv4 works). The body goes in on stdin, so it is never parsed.
    try:
        r = run(["curl", "-4", "-sS", "--max-time", "30", "--fail-with-body",
                 "-H", f"Title: {title}", "-H", f"Priority: {priority}", "-H", f"Tags: {tags}",
                 "--data-binary", "@-", f"https://ntfy.sh/{topic}"],
                check=False, timeout=60, input=body)
        if r.returncode != 0:
            print(f"ntfy send failed: {r.stdout.strip()} {r.stderr.strip()}", file=sys.stderr)
        return r.returncode == 0
    except Exception as exc:  # a failed notification must not fail the update
        print(f"ntfy send failed: {exc}", file=sys.stderr)
        return False


def systemctl(*args, timeout=1800):
    return run(["systemctl", "--user", *args], check=False, timeout=timeout)


def restart_healthy(container):
    """Restart <container>.service; True when it is active (healthy, via Notify=healthy)."""
    try:
        r = systemctl("restart", f"{container}.service")
    except subprocess.TimeoutExpired:
        return False
    return r.returncode == 0 and systemctl("is-active", f"{container}.service").stdout.strip() == "active"


def start_dependents():
    """A failed start stops the units that Require= it (grafana and telegraf on
    victoria-metrics, vdirsyncer on radicale, ...), and restarting the dependency
    later does not bring them back. Starting homelab.target again does: its
    Wants= chain re-queues every enabled container and is a no-op for running ones."""
    r = systemctl("start", "homelab.target")
    return r.returncode == 0


def list_tags(image):
    r = run(["podman", "search", "--list-tags", "--limit", "10000",
             "--format", "{{.Tag}}", image], timeout=300)
    return r.stdout.split()


# --- subcommands -----------------------------------------------------------

def cmd_auto_update(cfg, _args):
    with lock():
        r = run(["podman", "auto-update", "--format", "json"], check=False, timeout=7200)
        restored = start_dependents()
    try:
        results = json.loads(r.stdout or "[]")
    except json.JSONDecodeError:
        results = []
    changed = [x for x in results if x.get("Updated") not in ("false", False)]
    lines = [f"{x['ContainerName']}: {x['Updated']} ({x['Image']})" for x in changed]
    if not restored:
        lines.append("systemctl --user start homelab.target failed after the update")
    if r.returncode != 0:
        lines.append(f"podman auto-update exited {r.returncode}: {r.stderr.strip()[-800:]}")
    if lines:
        bad = r.returncode != 0 or not restored or any(x.get("Updated") != "true" for x in changed)
        notify(cfg, "edge: podman auto-update" + (" needs attention" if bad else ""),
               lines, priority="high" if bad else "default",
               tags="warning" if bad else "package")
    else:
        print("podman auto-update: nothing to update")
    return r.returncode


def cmd_track(cfg, args):
    state_path = cfg["state_file"]
    try:
        with open(state_path, encoding="utf-8") as fh:
            state = json.load(fh)
    except (OSError, json.JSONDecodeError):
        state = {"failed": {}}
    lines, problems = [], False
    with lock():
        for e in cfg["images"]:
            name, pattern = e["container"], e["pattern"]
            current = effective_tag(cfg, e)
            cur_v = version(pattern, current)
            try:
                tags = list_tags(e["image"])
            except Exception as exc:
                lines.append(f"{name}: listing tags failed: {exc}")
                problems = True
                continue
            failed = state["failed"].get(name)
            candidates = sorted(
                ((version(pattern, t), t) for t in tags
                 if version(pattern, t) and t != failed and version(pattern, t) > cur_v),
                reverse=True)
            if not candidates:
                print(f"{name}: {current} is current")
                continue
            new = candidates[0][1]
            if args.dry_run:
                lines.append(f"{name}: would update {current} -> {new}")
                continue
            try:
                run(["podman", "pull", "--quiet", f"{e['image']}:{new}"], timeout=1800)
            except Exception as exc:
                lines.append(f"{name}: pull of {new} failed, staying on {current}: {exc}")
                problems = True
                continue
            previous = None
            if os.path.exists(drop_in_path(cfg, name)):
                with open(drop_in_path(cfg, name), encoding="utf-8") as fh:
                    previous = fh.read()
            write_drop_in(cfg, e, new)
            systemctl("daemon-reload")
            if restart_healthy(name):
                state["failed"].pop(name, None)
                lines.append(f"{name}: {current} -> {new}")
                continue
            # Roll back: restore the previous drop-in (or none) and restart.
            problems = True
            state["failed"][name] = new
            if previous is None:
                remove_drop_in(cfg, name)
            else:
                with open(drop_in_path(cfg, name), "w", encoding="utf-8") as fh:
                    fh.write(previous)
            systemctl("daemon-reload")
            ok = restart_healthy(name)
            lines.append(f"{name}: {new} did not become healthy; rolled back to {current}"
                         + ("" if ok else " BUT THE ROLLBACK IS NOT HEALTHY EITHER"))
        if not args.dry_run:
            if not start_dependents():
                lines.append("systemctl --user start homelab.target failed after the updates")
                problems = True
            os.makedirs(os.path.dirname(state_path), exist_ok=True)
            with open(state_path, "w", encoding="utf-8") as fh:
                json.dump(state, fh, indent=2)
    drift = drift_messages(cfg)
    if drift:
        lines += ["", "Repo pins behind the host:"] + drift
    if args.dry_run:
        print("\n".join(lines))
    elif lines:
        notify(cfg, "edge: image-track" + (" needs attention" if problems else ""), lines,
               priority="high" if problems else "default",
               tags="warning" if problems else "package")
    return 1 if problems else 0


def cmd_reconcile(cfg, _args):
    errors, removed = [], []
    tracked = {e["container"]: e for e in cfg["images"]}
    for e in cfg["images"]:
        if not version(e["pattern"], e["pin"]):
            errors.append(f"{e['container']}: pin {e['pin']} does not match its pattern "
                          f"{e['pattern']} (update the pattern on a major upgrade)")
    if errors:
        print(json.dumps({"errors": errors}))
        return 2
    with lock():
        qdir = cfg["quadlet_dir"]
        for d in sorted(os.listdir(qdir)):
            if not d.endswith(".container.d"):
                continue
            name = d[: -len(".container.d")]
            found = read_drop_in(cfg, name)
            if not found and not os.path.exists(drop_in_path(cfg, name)):
                continue
            e = tracked.get(name)
            keep = False
            if e and found and found[0] == e["image"]:
                dv, pv = version(e["pattern"], found[1]), version(e["pattern"], e["pin"])
                keep = dv is not None and dv > pv
            if not keep:
                remove_drop_in(cfg, name)
                removed.append(name)
    print(json.dumps({"removed": removed, "drift": drift_messages(cfg)}))
    return 0


def cmd_status(cfg, _args):
    for e in cfg["images"]:
        eff = effective_tag(cfg, e)
        mark = "" if eff == e["pin"] else "   <- host ahead of repo"
        print(f"{e['container']:18} pin {e['pin']:16} running {eff}{mark}")
    return 0


def newer_releases(pin, tags):
    """(newest in the pin's major.minor series, newest overall), each None if not newer.

    Only tags of the same shape count: v1.0.2 -> v<n>.<n>.<n>. That leaves out betas,
    moving tags (latest, 2.1-alpine) and other variants (2.1.4-openssl)."""
    pattern = re.sub(r"[0-9]+", "([0-9]+)", re.escape(pin))
    cur = version(pattern, pin)
    newer = sorted((version(pattern, t), t) for t in set(tags)
                   if version(pattern, t) and version(pattern, t) > cur)
    series = [t for v, t in newer if v[:2] == cur[:2]]
    return (series[-1] if series else None), (newer[-1][1] if newer else None)


def cmd_router_check(cfg, args):
    path = cfg["router_state_file"]
    try:
        with open(path, encoding="utf-8") as fh:
            old = json.load(fh)
    except (OSError, json.JSONDecodeError):
        old = {}
    # Per image: the releases last reported, and the number of failed checks in a row.
    state, lines, report, broken = {}, [], {}, []
    for name, ref in cfg["router_images"].items():
        image, _, pin = ref.rpartition(":")
        seen = old.get(name, {})
        state[name] = {"seen": seen.get("seen"), "failures": 0}
        try:
            tags = list_tags(image)
            if pin not in tags:
                raise ValueError(f"{pin} is not among the {len(tags)} tags listed")
            series, newest = newer_releases(pin, tags)
        except Exception as exc:
            detail = (getattr(exc, "stderr", None) or str(exc)).strip()[-300:]
            print(f"{name}: checking {ref} failed: {detail}", file=sys.stderr)
            state[name]["failures"] = seen.get("failures", 0) + 1
            # A registry hiccup isn't worth a message; a check that stays broken is.
            if state[name]["failures"] == 3:
                broken.append(name)
                lines.append(f"{name}: checking {ref} failed 3 times in a row: {detail}")
            continue
        found = [pin, series, newest]
        if not newest:
            print(f"{name}: {pin} is current")
            state[name]["seen"] = None
        elif args.dry_run or found != seen.get("seen"):
            text = f"{name}: {pin} -> {series or newest}"
            if series and newest != series:
                text += f", or {newest}"
            if newest != series:
                text += " (a new series: read the release notes first)"
            lines.append(text)
            report[name] = found
        else:
            print(f"{name}: {newest} is available, already reported")
    if args.dry_run:
        print("\n".join(lines))
        return 0
    sent = True
    if lines:
        sent = notify(cfg, "Router: container updates" + (" (check needs attention)" if broken else ""),
                      lines + ["", "Steps: router/README.md, Updating the images."],
                      priority="high" if broken else "default",
                      tags="warning" if broken else "package")
    for name in state:
        if sent and name in report:
            state[name]["seen"] = report[name]
        if not sent and name in broken:
            state[name]["failures"] -= 1  # report it tomorrow
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        json.dump(state, fh, indent=2)
    os.replace(path + ".tmp", path)
    return 0 if sent and not any(s["failures"] for s in state.values()) else 1


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("auto-update")
    t = sub.add_parser("track")
    t.add_argument("--dry-run", action="store_true", help="report candidates, change nothing")
    sub.add_parser("reconcile")
    sub.add_parser("status")
    r = sub.add_parser("router-check")
    r.add_argument("--dry-run", action="store_true", help="print what is available, send and store nothing")
    args = p.parse_args()
    cfg = load_config()
    return {"auto-update": cmd_auto_update, "track": cmd_track,
            "reconcile": cmd_reconcile, "status": cmd_status,
            "router-check": cmd_router_check}[args.cmd](cfg, args)


if __name__ == "__main__":
    sys.exit(main())
