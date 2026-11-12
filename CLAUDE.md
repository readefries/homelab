# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Repo Is

A homelab infrastructure repository managing a k3s Kubernetes cluster on Proxmox, using Ansible for host/cluster provisioning and a mix of raw Kubernetes manifests and Helm charts for application deployments. The primary domain is `xs4some.nl`.

## Common Commands

### Ansible — Infrastructure & Workloads

```bash
# Full stack (infra + workloads)
ansible-playbook -i host-config/ansible/inventory host-config/ansible/deploy-all.yaml

# Just Kubernetes infrastructure (k3s, MetalLB, cert-manager)
ansible-playbook -i host-config/ansible/inventory host-config/ansible/k8s-infra.yaml

# Just application workloads
ansible-playbook -i host-config/ansible/inventory host-config/ansible/deploy-workloads.yaml

# Single service (use --tags or limit to role name)
ansible-playbook -i host-config/ansible/inventory host-config/ansible/deploy-workloads.yaml --tags <service>
```

### Kubernetes — Direct Apply

Most services with raw manifests follow this pattern:
```bash
kubectl apply -f <service>/k8s/
```

For Helm-based services (check for `helm/values.yaml`):
```bash
helm upgrade --install <release> <chart-repo>/<chart> -f <service>/helm/values.yaml -n <namespace>
```

Some services have convenience `deploy.sh` scripts: dns, metallb, monitoring, photos.

### Container Images

Custom images (backup runner, www) use Podman:
```bash
podman build -f <service>/Containerfile -t <image>:<tag>
```

## Architecture

### Cluster Nodes

Two nodes: `asgard` (primary control plane) and `mnemonic` (secondary node). The DNS primary/secondary pair is pinned one-per-node via node selector. Per-node config lives in `host-config/ansible/host_vars/`.

### Networking

- **Distribution**: k3s with dual-stack networking
  - Pod CIDR IPv4: `10.42.0.0/16`, IPv6: `fd00:10:42::/56`
  - Service CIDR IPv4: `10.43.0.0/16`, IPv6: `fd00:10:43::/112`
- **Load balancer**: MetalLB (Layer2) with separate IPv4 (`172.16.3.1–254`) and IPv6 (`2a02:a457:f2c0:0:1::/80`) pools
- **Ingress**: Traefik (in `kube-system`) with Let's Encrypt via cert-manager (HTTP-01)
- **Storage**: Longhorn for distributed PVCs

### IPv6 Dual-Stack Gotcha

MetalLB IPv6 pool **must** be in the same `/64` subnet as the node's interface for NDP to work. See `IPv6-DUAL-STACK.md` for the full rundown. Services that need IPv6 must bind to `::` (e.g., the `dns` jail's AdGuard Home binds `::`). LoadBalancer services require:

```yaml
spec:
  ipFamilyPolicy: PreferDualStack
  ipFamilies: [IPv4, IPv6]
```

### Deployment Patterns

Two patterns exist side by side:

| Pattern | When used | Location |
|---|---|---|
| Raw Kubernetes YAML | Simpler/custom services | `<service>/k8s/*.yaml` |
| Helm + values override | Complex upstream charts | `<service>/helm/values.yaml` |

Secrets are managed as Kubernetes `Secret` objects and are **gitignored** — they must be created manually or via Ansible vault before applying manifests. Ansible roles use Jinja2 templates (`templates/secret-*.yaml.j2`) to render secrets from vault variables.

### Ingress

All public-facing services use Traefik `IngressRoute` CRDs (not standard `Ingress` objects) with TLS termination via cert-manager `ClusterIssuer`. The issuer config lives in `cert-manager/clusterissuer.yaml`.

Non-k8s services (Proxmox, router, Home Assistant, switches) are routed via static configs in `traefik/hosts/`.

### Authentication (Forward-Auth)

Retired (2026-07-26) along with Pocket-ID — the k8s OIDC provider and the `kube-system/forward-auth` Traefik middleware were both decommissioned when Pocket-ID's workload was removed. Pocket-ID was later rebuilt as the `pocket_id` FreeBSD jail (`auth.xs4some.nl`, see `jails/pocket-id/`), but only as an OIDC provider — its sole client is Grafana in the `metrics` jail. There is no forward-auth equivalent in front of the jail-side services, and Vaultwarden/Immich are deliberately not wired to it.

### Backups

A custom backup container (`backup/Containerfile`) runs as Kubernetes `CronJob`s per service, archiving PVC data to Filen encrypted cloud storage. Key env vars per CronJob: `TARGET_DIR`, `FILEN_DEST`, `RETENTION_DAYS`. Most stateful services have since migrated to FreeBSD jails (see below), which use a separate jail-native backup script (`jails/backup/files/jail-backup.sh`) instead.

### DNS

Retired from k8s (2026-07-26). Recursive DNS is served by the `dns` FreeBSD jail (see `jails/dns/`) — CoreDNS/Unbound/Pi-hole/Technitium's Helm-based k8s stack (`dns/helm/`) was torn down once the jail was confirmed serving live traffic. Authoritative DNS ran on a separate `authdns` jail for a while too; that role/service was retired (2026-09) — zone authority moved elsewhere.

### Monitoring

Retired from k8s (2026-07-26) along with `mqtt`. Prometheus + Alertmanager (`monitoring/`) and the MQTT broker (`mqtt/`) were removed once confirmed unused/superseded. Both have since been recreated as jails: `metrics` (Telegraf → VictoriaMetrics → Grafana at `grafana.xs4some.nl`, LAN-only, alerting via ntfy; see `jails/metrics/`) and `mqtt` (Mosquitto, feeding `zigbee2mqtt`, `p1meter` and `automations`; see `jails/mqtt/`).

### Ansible Roles

Roles live in `host-config/ansible/roles/`. Each service typically has its own role. Infrastructure roles include `k3s-install`, `metallb`, `cert-manager`, `traefik`, `ufw`, `ipv6-forwarding`, `k8s-namespaces`.

### CI Runners

`codeberg-runner/helm/` deploys a Forgejo/Codeberg Actions runner (`thinkst`-style upstream chart) into the cluster; the registration token comes from a pre-created `runner-token` Secret, not the vault-template pattern used elsewhere. Repo workflows themselves live in `.forgejo/workflows/` (e.g. rebuilding the backup container image).

### FreeBSD Jails

`jails/` holds an increasingly large chunk of the actual homelab — services are being migrated off k3s onto Bastille-managed FreeBSD jails, fronted by a single Caddy `ingress` jail (TLS termination + hostname routing, the jail-side equivalent of Traefik + cert-manager). Already live and migrated: `vaultwarden`, `syncthing`, `dns` (recursive DNS), `caldav` (Radicale CalDAV/CardDAV), `mqtt`, `zigbee2mqtt`, `p1meter`, `automations`, `metrics`, `unifi`, `pocket_id`, `backup`, `redis` + Immich (podman/ocijail containers), and a FreeBSD Forgejo runner (`codeberg_runner_bsd`). Jails track the `latest` pkg branch and get a snapshotted nightly `pkg upgrade` (`bastille-install` role, `pkg_branch` in group_vars); run Ansible from the `develop` distrobox (not installed on the workstation host). `asgard`, a brief second host, was decommissioned 2026-09 (hardware sold) — `mnemonic` is the sole host now. `authdns` (authoritative DNS) was also retired 2026-09; zone authority moved elsewhere (deSEC). The websites (`xs4some.nl`, `readefries.nl`) moved off the `web` jail to Codeberg Pages (2026-11-12), published from `codeberg.org/readefries/web`. Remote access is WireGuard on the RB5009 (`router/`); Tailscale was retired 2026-11-11. See `jails/README.md` for the architecture and `jails/<service>/README.md` for per-service deploy/runbook notes. When a service migrates, remember to also tear down its old k8s workload/namespace — repo file removal and live cluster deletion are two separate steps and have drifted apart before.

## Repo Layout

```
host-config/         # Ansible: Proxmox host setup + k3s cluster provisioning
jails/                # FreeBSD Bastille jails (migrated services) + their own Ansible
cert-manager/         # TLS ClusterIssuer
traefik/              # Ingress controller config + static host routes (traefik/hosts/)
metallb/              # LoadBalancer IP pools
backup/               # Shared backup container image (k8s side; jails have their own script)
longhorn/              # Storage class config
<service>/             # One directory per remaining k8s-deployed application
  k8s/                 # Raw manifests (namespace, deployment, pvc, ingress, ...)
  helm/                # Helm values overrides
  README.md            # Deployment notes and operational runbook
```
