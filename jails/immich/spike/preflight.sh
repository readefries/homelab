#!/bin/sh
# Phase 0 preflight for the Immich stack — READ-ONLY.
#
# Changes nothing. Every check either reads state or reports what is missing and the
# command that would fix it. Run it on BOTH hosts before touching anything:
#
#   mnemonic: full stack (server + postgres + redis) — needs the disk
#   asgard:  immich-ml only — needs the RAM
#
# Usage:  sh preflight.sh [mnemonic|asgard]
#         (defaults to guessing from `hostname -s`)
#
# This answers the cheap half of the Phase 0 gate. The expensive half — does the stack
# actually come up, and does immich-server bind an address the ingress jail can reach —
# is manual and lives in RESULTS.md. Do not skip it: this script passing means "nothing
# obviously blocks the attempt", not "it works".
set -u

ROLE=${1:-}
[ -z "$ROLE" ] && ROLE=$(hostname -s)

pass=0
warn=0
fail=0

ok()   { printf '  [ ok ]  %s\n' "$*"; pass=$((pass + 1)); }
note() { printf '  [warn]  %s\n' "$*"; warn=$((warn + 1)); }
bad()  { printf '  [FAIL]  %s\n' "$*"; fail=$((fail + 1)); }
hdr()  { printf '\n=== %s ===\n' "$*"; }
fix()  { printf '          fix: %s\n' "$*"; }

printf 'Immich Phase 0 preflight — host=%s role=%s\n' "$(hostname -s)" "$ROLE"

# ---------------------------------------------------------------- base system
hdr "Base system"

rel=$(freebsd-version -u 2>/dev/null || uname -r)
case "$rel" in
  15.*) ok "FreeBSD $rel (daemonless builds target 15.x)" ;;
  *)    note "FreeBSD $rel — daemonless images are built against 15.x; unverified here" ;;
esac

case "$(uname -m)" in
  amd64) ok "arch amd64" ;;
  *)     bad "arch $(uname -m) — daemonless publishes amd64 only" ;;
esac

# AVX decides which immich-ml image variant is usable (`latest` vs `no-avx`).
if grep -q 'AVX' /var/run/dmesg.boot 2>/dev/null; then
  ok "CPU reports AVX (use the default immich-ml tag)"
else
  note "no AVX seen in dmesg.boot — may need the immich-ml 'no-avx' image variant"
  fix "verify with: sysctl -n hw.instruction_sse hw.model; grep Features /var/run/dmesg.boot"
fi

# ---------------------------------------------------------------- resources
hdr "Resources"

# Free RAM: count free + inactive + cache pages, which is what is actually reclaimable.
pagesize=$(sysctl -n hw.pagesize)
freepg=$(sysctl -n vm.stats.vm.v_free_count)
inactpg=$(sysctl -n vm.stats.vm.v_inactive_count)
cachepg=$(sysctl -n vm.stats.vm.v_cache_count 2>/dev/null || echo 0)
free_gb=$(( (freepg + inactpg + cachepg) * pagesize / 1024 / 1024 / 1024 ))
total_gb=$(( $(sysctl -n hw.physmem) / 1024 / 1024 / 1024 ))

printf '  RAM: %s G free of %s G total\n' "$free_gb" "$total_gb"
case "$ROLE" in
  asgard) need=6 ;;   # immich-ml wants 2-4 G, leave headroom
  *)      need=6 ;;   # server + postgres + redis
esac
if [ "$free_gb" -ge "$need" ]; then
  ok "at least ${need} G free"
else
  bad "under ${need} G free — the stack will thrash or OOM"
fi

printf '  CPUs: %s\n' "$(sysctl -n hw.ncpu)"

# ---------------------------------------------------------------- zfs
hdr "ZFS"

if ! command -v zfs >/dev/null 2>&1; then
  bad "no zfs command"
else
  zpool list -o name,size,alloc,free,capacity,health 2>/dev/null | sed 's/^/  /'

  for ds in zroot/immich zroot/immich/library zroot/immich/pgdata zroot/immich-cache; do
    if zfs list -H -o name "$ds" >/dev/null 2>&1; then
      note "$ds already exists — Phase 1 has partly run, check its properties"
    fi
  done

  # The library is the thing that outgrows asgard. Report the number that matters.
  cap=$(zpool list -H -o free zroot 2>/dev/null)
  ok "zroot free: ${cap:-unknown}"
fi

# ---------------------------------------------------------------- podman
hdr "Podman / ocijail"

if ! command -v podman >/dev/null 2>&1; then
  note "podman not installed"
  fix "pkg install podman-suite podman-compose"
else
  ok "podman $(podman --version 2>/dev/null | awk '{print $3}')"

  if ! command -v podman-compose >/dev/null 2>&1; then
    note "podman-compose not installed"
    fix "pkg install podman-compose"
  else
    ok "podman-compose present"
  fi

  # ocijail >= 0.5.0 is a hard requirement: postgres (and .NET images) need it.
  if command -v ocijail >/dev/null 2>&1; then
    ov=$(ocijail --version 2>&1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    if [ -n "$ov" ]; then
      major=${ov%%.*}; rest=${ov#*.}; minor=${rest%%.*}
      if [ "$major" -gt 0 ] || [ "$minor" -ge 5 ]; then
        ok "ocijail $ov (>= 0.5.0 required for postgres)"
      else
        bad "ocijail $ov is too old — postgres needs >= 0.5.0"
      fi
    else
      note "ocijail present but version unparseable: $(ocijail --version 2>&1 | head -1)"
    fi
  else
    note "ocijail not installed (comes with podman-suite)"
  fi

  if [ "$(sysrc -n podman_enable 2>/dev/null)" = "YES" ]; then
    ok "podman_enable=YES"
  else
    note "podman_enable not set"
    fix "sysrc podman_enable=YES"
  fi
fi

# ---------------------------------------------------------------- fdescfs
hdr "fdescfs (required by conmon for restart policies)"

if mount | grep -q ' on /dev/fd '; then
  ok "/dev/fd mounted"
else
  note "/dev/fd not mounted — conmon cannot support container restart policies"
  fix "mount -t fdescfs fdesc /dev/fd  +  'fdesc /dev/fd fdescfs rw 0 0' in /etc/fstab"
fi

# ---------------------------------------------------------------- pf
hdr "pf (this is the integration risk — read carefully)"

if kldstat -q -m pf 2>/dev/null; then
  ok "pf module loaded"
else
  note "pf module not loaded"
fi

if [ "$(sysctl -n net.pf.filter_local 2>/dev/null || echo unset)" = "1" ]; then
  ok "net.pf.filter_local=1"
else
  note "net.pf.filter_local is not 1 — podman networking needs it"
  fix "sysctl net.pf.filter_local=1  +  add to /etc/sysctl.conf"
  printf '          CAUTION: this changes pf behaviour host-wide, on a host that also\n'
  printf '          runs ingress and DNS rdr rules. Verify those still work afterwards.\n'
fi

if grep -q 'cni-rdr' /etc/pf.conf 2>/dev/null; then
  ok "cni-rdr anchors already present in /etc/pf.conf"
else
  note "no cni-rdr anchors in /etc/pf.conf — podman port publishing will not work"
  fix "add nat-anchor/rdr-anchor \"cni-rdr/*\" as a THIRD blockinfile marker"
fi

# Show what already owns pf.conf, so the ordering problem is visible rather than
# discovered later. nat/rdr are first-match-wins in pf, unlike filter rules.
printf '\n  Existing Ansible-managed blocks in /etc/pf.conf:\n'
grep -n 'ANSIBLE MANAGED' /etc/pf.conf 2>/dev/null | sed 's/^/    /' || printf '    (none)\n'
printf '  Existing translation rules:\n'
grep -nE '^\s*(rdr|nat|binat)' /etc/pf.conf 2>/dev/null | sed 's/^/    /' || printf '    (none)\n'

# ---------------------------------------------------------------- addressing
hdr "Addressing"

for addr in 172.16.3.17 172.16.2.17; do
  if ifconfig | grep -q "inet $addr "; then
    note "$addr is already configured on this host"
  elif ping -c1 -t1 "$addr" >/dev/null 2>&1; then
    bad "$addr answers ping from elsewhere — the .17 allocation is NOT free"
  else
    ok "$addr free"
  fi
done

# ---------------------------------------------------------------- summary
hdr "Summary"
printf '  ok=%s  warn=%s  fail=%s\n\n' "$pass" "$warn" "$fail"
if [ "$fail" -gt 0 ]; then
  printf 'BLOCKED: resolve the [FAIL] items before continuing.\n'
  exit 1
fi
printf 'Nothing hard-blocks the attempt. Now do the manual half — see RESULTS.md.\n'
printf 'Passing this script does NOT mean the stack works.\n'
exit 0
