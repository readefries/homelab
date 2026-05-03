# DNS With Technitium, Unbound, and Traefik

Privacy-focused DNS setup using Technitium DNS Server for filtering and Unbound for upstream resolution.

## Architecture

```
LAN clients / DoH / DoT
    |
    v
  Technitium DNS (asgard + midgard)
    |
    v
  Unbound
```

- **Technitium DNS**: DNS frontend, web UI, blocklists, and forwarding
- **Unbound**: Upstream recursive resolvers pinned one per node
- **Exposure chart**: MetalLB, Traefik DoH/DoT, and admin ingress

## Deploy

```bash
./deploy.sh
```

## Use It

Configure devices to use DoH or raw DNS:

**Kid devices:** `http://10.89.0.3:30054/dns-query`  
**Adult devices:** `http://10.89.0.3:30055/dns-query`

Test with curl:
```bash
curl -H 'accept: application/dns-json' \
  'http://10.89.0.3:30054/dns-query?name=google.com&type=A'
```

## Check Status

Admin UI: `https://pihole.xs4some.nl`

The default migration keeps using the existing `pihole-asgard-admin` and `pihole-midgard-admin`
secrets for the Technitium admin password.

## Update Blocklists

Check the rollout:

```bash
kubectl get pods -n dns-system
kubectl get svc -n dns-system
kubectl logs -n dns-system deployment/technitium-asgard
```

Technitium only reads its bootstrap environment variables on first start. After the PVC is
initialized, ongoing config changes should be made through the web UI or API.