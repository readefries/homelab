# Static Website

This directory contains Kubernetes and Helm configuration for deploying the static website serving multiple domains.

## Overview

The website serves content for:
- `xs4some.nl` and `www.xs4some.nl`
- `readefries.nl` and `www.readefries.nl`
- `de.readefries.nl` (Frisian language version from `/fy` folder)

## Components

### Container Image
- **Containerfile**: Builds nginx container with static content from GitHub repository
- **nginx.conf**: Nginx configuration with language-based routing logic

### Helm Chart
- **helm/chart/**: Helm chart for website Deployment, Service, IngressRoutes, and nightly restart CronJob

## Deployment

### Prerequisites
- Kubernetes cluster with kubectl configured
- Traefik ingress controller installed
- Let's Encrypt cert resolver configured in Traefik

### Deploy (Recommended: Helm)
```bash
helm upgrade --install website ./helm/chart -n website --create-namespace
```

### Render Before Apply (Optional)
```bash
helm template website ./helm/chart -n website
```

## Building Container Image

To rebuild the container image:
```bash
podman build -t codeberg.org/readefries/xs4some:latest -f Containerfile .
podman push codeberg.org/readefries/xs4some:latest
```

## Monitoring

Check deployment status:
```bash
kubectl -n website get pods -l app=website
kubectl -n website get svc website
kubectl -n website get ingressroute
```

View logs:
```bash
kubectl -n website logs -l app=website -f
```

## Configuration

### Language Routing
The nginx configuration routes traffic based on domain:
- `de.readefries.nl` and `readefries.nl` → serves content from `/fy/` folder
- Other domains → serves content from root folder

### Resources
- CPU: 50m request, 200m limit
- Memory: 64Mi request, 128Mi limit
