#!/bin/bash

set -e

echo "🚀 Deploying DNS System (Helm)"
echo "=================================================="

# Check if kubectl is available
if ! command -v kubectl &> /dev/null; then
    echo "❌ kubectl not found. Please install kubectl first."
    exit 1
fi

# Check cluster connectivity
echo "📡 Checking cluster connectivity..."
if ! kubectl cluster-info &> /dev/null; then
    echo "❌ Cannot connect to Kubernetes cluster. Please check your kubeconfig."
    exit 1
fi

echo "✅ Connected to cluster"
echo ""

echo "📦 Ensuring namespace exists..."
kubectl create namespace dns-system --dry-run=client -o yaml | kubectl apply -f -

echo "📚 Ensuring Pi-hole Helm repo exists..."
helm repo add mojo2600 https://mojo2600.github.io/pihole-kubernetes/ >/dev/null 2>&1 || true
helm repo update >/dev/null

echo "🌐 Deploying Unbound..."
helm upgrade --install dns-unbound ./helm/unbound -n dns-system

echo "🔄 Deploying Orbital Sync..."
helm upgrade --install orbital-sync ./helm/orbital-sync -n dns-system

echo "🛡️  Deploying Pi-hole (asgard)..."
helm upgrade --install pihole-asgard mojo2600/pihole -n dns-system -f ./pihole/primary-values.yaml

echo "🛡️  Deploying Pi-hole (midgard)..."
helm upgrade --install pihole-midgard mojo2600/pihole -n dns-system -f ./pihole/secondary-values.yaml

echo "🌍 Deploying DNS exposure (LB + DoH + DoT + Pi-hole web ingress)..."
helm upgrade --install dns-exposure ./helm/exposure -n dns-system

echo "⏳ Waiting for Pi-hole pods to be ready..."
kubectl wait --namespace dns-system --for=condition=ready pod --selector=app=pihole --timeout=180s

echo ""
echo "✅ Deployment complete!"
echo ""
echo "📊 Getting service status..."
kubectl get all -n dns-system

echo ""
echo "=================================================="
echo "🎉 DNS System is deployed!"
echo ""
echo "Access Information:"
echo "-------------------"

echo "Pi-hole Web UI: https://pihole.xs4some.nl"
echo "Pi-hole Admin Password: from secret pihole-asgard-admin"
echo ""

# Get DoH endpoint
echo "DoH Endpoint (standard): https://dns.xs4some.nl/dns-query"
echo "DoH Endpoint (kids): https://kids.xs4some.nl/dns-query"
echo ""

echo "DNS Server (for local network):"
echo "  Standard: 172.16.2.3 / 172.16.3.2"
echo "  Kids: 172.16.2.1 / 172.16.3.0"

echo ""
echo "Configuration Details:"
echo "----------------------"
echo "• Unbound: Queries DNS root servers directly"
echo "• Pi-hole: Uses Unbound as upstream, blocks ads/trackers"
echo "• Orbital Sync: Keeps Pi-hole instances synchronized"
echo "• Exposure chart: Publishes DNS/DoH/DoT and Pi-hole web ingress"
echo ""
