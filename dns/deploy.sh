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

echo "🌐 Deploying Unbound..."
helm upgrade --install dns-unbound ./helm/unbound -n dns-system

echo "🛡️  Deploying Technitium DNS (asgard)..."
helm upgrade --install technitium-asgard ./helm/technitium -n dns-system -f ./technitium/primary-values.yaml

echo "🛡️  Deploying Technitium DNS (midgard)..."
helm upgrade --install technitium-midgard ./helm/technitium -n dns-system -f ./technitium/secondary-values.yaml

echo "🌍 Deploying DNS exposure (LB + DoH + DoT + Technitium web ingress)..."
helm upgrade --install dns-exposure ./helm/exposure -n dns-system

echo "⏳ Waiting for Technitium pods to be ready..."
kubectl rollout status deployment/technitium-asgard -n dns-system --timeout=180s
kubectl rollout status deployment/technitium-midgard -n dns-system --timeout=180s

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

echo "Technitium Web UI: https://pihole.xs4some.nl"
echo "Technitium Admin Password: from secret pihole-asgard-admin"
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
echo "• Technitium: Uses Unbound as upstream, blocks ads/trackers"
echo "• Exposure chart: Publishes DNS/DoH/DoT and Technitium web ingress"
echo ""
