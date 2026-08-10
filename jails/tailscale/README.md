# Tailscale (host-level, not a jail)

Remote access to the LAN without putting anything new on the WAN. Both hosts run
`tailscaled` as **subnet routers** advertising `172.16.0.0/22`.

**Status: deployed, awaiting authentication (2026-08-09).** `tailscaled` is running on
both hosts with `tailscale0` up, forwarding enabled, and preferences ready — but neither
host is logged in yet. See "Bringing it up" below.

Like `alerting/`, this directory documents a **host-level** role with no jail of its own.

## Why not a jail, or a container

This was tested rather than assumed, because "everything is a jail here" is the obvious
expectation and it does not survive contact with the network stack.

| Where | `/dev/tun` | `ifconfig tun create` |
|---|---|---|
| shared-IP Bastille jail | — | not permitted |
| ocijail, `--network=host` | absent | `SIOCIFCREATE2: Operation not permitted` |
| ocijail, `--network=host --privileged` | **still absent** | **still not permitted** |
| ocijail, `--network=bridge` (VNET) | absent | **succeeds** (`tun0`) |
| the host | n/a | works |

`--privileged` does not help, unlike the GPU passthrough case in
[`../immich/README.md`](../immich/README.md). That is not a device-node problem: under
`--network=host` the container is a **non-VNET jail sharing the host's network stack**, and
interface creation is denied to any non-VNET jail regardless of what devfs exposes. devfs
cannot grant a network-stack privilege.

Bridge/VNET mode *can* create the interface, so a container is not flatly impossible — but
it would cost all three of:

1. **Reversing the CNI decision.** `--network=bridge` needs the `cni-rdr` pf anchors,
   outbound NAT and `net.pf.filter_local=1` that `podman-host` deliberately avoids; the
   Immich spike called avoiding that its single biggest simplification.
2. **`--privileged`** for the TUN device — on the one container whose entire job is
   bridging the tailnet to the LAN. The worst possible candidate for a wide-open devfs.
3. **Putting the router behind NAT**, on a bridge network rather than the LAN it routes for.

So it runs on the host, and that is the right place on the merits anyway: a subnet router
forwards packets on behalf of the host's LAN. It is a routing function, the same category
as `pf` and `carp` — both already host-level roles here — not an application.

## What it does and does not do

**Subnet router, not exit node.** These are separate flags and only the first is wanted:

- `--advertise-routes=172.16.0.0/22` — "I can reach this network." A client sends only
  LAN-destined traffic over the tailnet; everything else goes straight out its own
  connection.
- `--advertise-exit-node` — "send *all* your internet traffic through my house." **Not
  offered.** `tailscaled_exitnode_enable=NO` is set explicitly rather than left to default.

The full `/22` is deliberate: it reaches the things that are *not* jails — Proxmox, the
router, the switches. Narrow it to `172.16.2.0/24,172.16.3.0/24` in
`tailscale_advertise_routes` if the tailnet should only ever see the jails.

Both hosts advertise the same routes, as redundant subnet routers. Tailscale handles the
failover itself — same active/passive intent as CARP, different mechanism.

## Two implementation details that are load-bearing

**`tailscaled_up_args` is deliberately empty.** The port's rc.d runs
`tailscale up ${tailscaled_up_args}` from `tailscaled_poststart` on *every* service start,
and on an unauthenticated host `tailscale up` prints an auth URL and **blocks**. At boot
that stalls the rc sequence on a machine serving live DNS and HTTPS. Preferences are
applied with `tailscale set` instead, which persists them into `tailscaled_state_dir`
(`/var/db/tailscale`) and survives reboots without `up` ever running again.

**`--accept-dns=false`, always.** These hosts pin their own resolvers so `pkg` never
depends on the dns jail (see `bastille-install`), and they *are* this network's nameservers.
Letting Tailscale rewrite `/etc/resolv.conf` would break that and could make a nameserver
depend on the tailnet to resolve anything.

## No auth key, on purpose

There is no Tailscale auth key in the vault. A reusable key is a long-lived credential that
can add machines to the tailnet; for two hosts, two one-time browser logins avoid storing
it at all. The role detects the logged-out state and prints the exact command rather than
hanging.

## Bringing it up

```sh
# 1. On EACH host, once. Prints a URL — open it and approve the machine.
sudo tailscale up --advertise-routes=172.16.0.0/22 --accept-dns=false

# 2. Approve the routes in the admin console. Advertising is NOT enough — routes stay
#    inert until an admin enables them:
#      Machines -> <host> -> Edit route settings -> enable 172.16.0.0/22
#    Do this for one host first and confirm, rather than both at once.

# 3. Re-run the play. It applies preferences idempotently now that the host is logged in.
ansible-playbook -i inventory site.yaml --tags tailscale
```

Then, in the admin console under **DNS**, add a **split DNS** nameserver so tailnet clients
resolve this network's names against the dns jail:

- Nameserver `172.16.3.5` (`carp_vip`), restricted to `xs4some.nl` and `readefries.nl`.

Only DNS for those two domains then goes home; everything else resolves normally on the
client. (Pointing *all* DNS at `172.16.3.5` instead also works and gives AdGuard's
filtering on mobile — a separate choice, not required by any of this.)

## The DNS half, and why the rewrite list is short

Split DNS alone is not enough. Without an internal answer, a tailnet client resolving
`byld.readefries.nl` gets the public address, leaves the tailnet, re-enters over the WAN,
and hits Caddy with a public source — which the `@lan remote_ip` guard **403s**. Working
DNS, forbidden page.

So the dns jail carries rewrites (`dns/files/AdGuardHome.yaml`) pointing those names at the
ingress VIP. The scope rule is exact:

> Rewrite a name **if and only if** its ingress route carries an `@lan remote_ip` guard.

Today that is three names: `byld.readefries.nl`, `photos.xs4some.nl`,
`syncthing.xs4some.nl`. Everything else the ingress fronts is public, so a tailnet client
reaches it over the public address perfectly well and needs nothing.

> **Never rewrite an apex domain.** An AdGuard rewrite answers its domain for *every*
> record type, returning NODATA for anything it cannot synthesise — so a rewrite on
> `xs4some.nl` or `readefries.nl` silently kills their MX, TXT/SPF, DKIM and DMARC for
> every LAN client. Found by testing on the CARP backup first: with the apex rewritten,
> `dig xs4some.nl MX` returned empty against that resolver and `10 mx.soverin.net.`
> against the untouched one. The subdomains above are safe precisely because their MX/TXT
> live at the apex, not on them.

Once routes are approved, the subnet router SNATs tailnet traffic to its own LAN address by
default, which is already inside `172.16.0.0/22` — so **the ingress Caddyfile needs no
change**. Only if SNAT were disabled (to preserve per-client source addresses) would
`100.64.0.0/10` have to be added to the `@lan` matcher.

## Not done

- **IPv6 routes.** Only the IPv4 `/22` is advertised. Advertising the ISP-delegated `/64`
  would also need `net.inet6.ip6.forwarding`, and was left out deliberately rather than
  half-done.
- **Route approval and split DNS** are console-side and cannot be driven from Ansible
  without an API token, which would be another vaulted credential for a one-time action.
