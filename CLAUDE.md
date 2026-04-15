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

Some services have convenience `deploy.sh` scripts (dns, gotify, metallb, monitoring, smokeping, photos).

### Container Images

Custom images (backup runner, syncthing, www) use Podman:
```bash
podman build -f <service>/Containerfile -t <image>:<tag>
```

## Architecture

### Cluster

- **Distribution**: k3s with dual-stack networking
  - Pod CIDR IPv4: `10.42.0.0/16`, IPv6: `fd00:10:42::/56`
  - Service CIDR IPv4: `10.43.0.0/16`, IPv6: `fd00:10:43::/112`
- **Load balancer**: MetalLB (Layer2) with separate IPv4 (`172.16.3.1–254`) and IPv6 pools
- **Ingress**: Traefik (in `kube-system`) with Let's Encrypt via cert-manager (HTTP-01)
- **Storage**: Longhorn for distributed PVCs; `hostPath` for Plex media

### IPv6 Dual-Stack Gotcha

MetalLB IPv6 pool **must** be in the same `/64` subnet as the node's interface for NDP to work. See `IPv6-DUAL-STACK.md` for the full rundown. Services that need IPv6 must bind to `::` (e.g., Vaultwarden uses `ROCKET_ADDRESS=::`).

### Deployment Patterns

Two patterns exist side by side:

| Pattern | When used | Location |
|---|---|---|
| Raw Kubernetes YAML | Simpler/custom services | `<service>/k8s/*.yaml` |
| Helm + values override | Complex upstream charts | `<service>/helm/values.yaml` |

Secrets are managed as Kubernetes `Secret` objects and are **gitignored** — they must be created manually or via Ansible vault before applying manifests.

### Ingress

All public-facing services use Traefik `IngressRoute` CRDs (not standard `Ingress` objects) with TLS termination via cert-manager `ClusterIssuer`. The issuer config lives in `cert-manager/clusterissuer.yaml`.

### Backups

A custom backup container (`backup/Containerfile`) runs as Kubernetes `CronJob`s per service, archiving PVC data to Filen encrypted cloud storage. Failures notify via Gotify.

### Authentication

Pocket-ID (Helm, `pocket-id/`) is the OpenID Connect provider used for SSO across services.

### Ansible Roles

Roles live in `host-config/ansible/roles/`. Each service typically has its own role. Infrastructure roles include `k3s-install`, `metallb`, `cert-manager`, `traefik`, `ufw`, `ipv6-forwarding`, `k8s-namespaces`.

## Repo Layout

```
host-config/        # Ansible: Proxmox host setup + k3s cluster provisioning
cert-manager/       # TLS ClusterIssuer
traefik/            # Ingress controller config
metallb/            # LoadBalancer IP pools
monitoring/         # Prometheus + Alertmanager
backup/             # Shared backup container image
longhorn/           # Storage class config
<service>/          # One directory per deployed application
  k8s/              # Raw manifests (namespace, deployment, pvc, ingress, ...)
  helm/             # Helm values overrides
  README.md         # Deployment notes and operational runbook
```
