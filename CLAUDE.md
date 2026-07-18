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

Custom images (backup runner, syncthing, www) use Podman:
```bash
podman build -f <service>/Containerfile -t <image>:<tag>
```

## Architecture

### Cluster Nodes

Two nodes: `asgard` (primary control plane) and `midgard` (secondary node). The DNS primary/secondary pair is pinned one-per-node via node selector. Per-node config lives in `host-config/ansible/host_vars/`.

### Networking

- **Distribution**: k3s with dual-stack networking
  - Pod CIDR IPv4: `10.42.0.0/16`, IPv6: `fd00:10:42::/56`
  - Service CIDR IPv4: `10.43.0.0/16`, IPv6: `fd00:10:43::/112`
- **Load balancer**: MetalLB (Layer2) with separate IPv4 (`172.16.3.1–254`) and IPv6 (`2a02:a457:f2c0:0:1::/80`) pools
- **Ingress**: Traefik (in `kube-system`) with Let's Encrypt via cert-manager (HTTP-01)
- **Storage**: Longhorn for distributed PVCs

### IPv6 Dual-Stack Gotcha

MetalLB IPv6 pool **must** be in the same `/64` subnet as the node's interface for NDP to work. See `IPv6-DUAL-STACK.md` for the full rundown. Services that need IPv6 must bind to `::` (e.g., Vaultwarden uses `ROCKET_ADDRESS=::`). LoadBalancer services require:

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

Pocket-ID (`pocket-id/`) is the OpenID Connect provider used for SSO across services. Most services use the `kube-system/forward-auth` Traefik middleware for SSO enforcement. To add forward-auth to an `IngressRoute`, attach the middleware:

```yaml
middlewares:
  - name: forward-auth
    namespace: kube-system
```

### Backups

A custom backup container (`backup/Containerfile`) runs as Kubernetes `CronJob`s per service, archiving PVC data to Filen encrypted cloud storage. Key env vars per CronJob: `TARGET_DIR`, `FILEN_DEST`, `RETENTION_DAYS`.

### DNS

CoreDNS + Unbound resolver with upstream round-robin to root servers. Helm-based (`dns/helm/`). Separate DoH endpoints: kids filtering on `:30054`, standard on `:30055`.

### Monitoring

Prometheus + Alertmanager in `monitoring/`. Pods are auto-scraped when annotated:
```yaml
annotations:
  prometheus.io/scrape: "true"
  prometheus.io/port: "<port>"
```
Alertmanager currently routes to a no-op `null` receiver — no notification channel is wired up.

### Ansible Roles

Roles live in `host-config/ansible/roles/`. Each service typically has its own role. Infrastructure roles include `k3s-install`, `metallb`, `cert-manager`, `traefik`, `ufw`, `ipv6-forwarding`, `k8s-namespaces`.

### CI Runners

`codeberg-runner/helm/` deploys a Forgejo/Codeberg Actions runner (`thinkst`-style upstream chart) into the cluster; the registration token comes from a pre-created `runner-token` Secret, not the vault-template pattern used elsewhere. Repo workflows themselves live in `.forgejo/workflows/` (e.g. rebuilding the backup and syncthing container images).

## Repo Layout

```
host-config/        # Ansible: Proxmox host setup + k3s cluster provisioning
cert-manager/       # TLS ClusterIssuer
traefik/            # Ingress controller config + static host routes (traefik/hosts/)
metallb/            # LoadBalancer IP pools
monitoring/         # Prometheus + Alertmanager
backup/             # Shared backup container image
longhorn/           # Storage class config
<service>/          # One directory per deployed application
  k8s/              # Raw manifests (namespace, deployment, pvc, ingress, ...)
  helm/             # Helm values overrides
  README.md         # Deployment notes and operational runbook
```
