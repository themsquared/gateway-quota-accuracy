#!/usr/bin/env bash
# Spins up a kind cluster running Envoy Gateway v1.10.0 + Agent Router (envoyproxy/ai-gateway) v1.3.0,
# with the QuotaPolicy rate-limit path wired up (Redis + the quota-aware ratelimit image).
#
# UNVERIFIED: this script was not run end-to-end in the environment that built this repo --
# the host's Docker Desktop had 13+ other kind clusters already running and the API server
# bootstrap kept timing out under that CPU contention (kubeadm: "client rate limiter Wait
# returned an error"), not anything wrong with this config. Every YAML and helm command below
# is copied verbatim from the Agent Router v1.3.0 docs/e2e test fixtures (see README), not
# invented. Run it on a quieter Docker host and open an issue if a step fails.
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-gateway-quota-accuracy}"

echo "==> Creating kind cluster '$CLUSTER_NAME'"
kind create cluster --name "$CLUSTER_NAME" --wait 180s

echo "==> Installing Envoy Gateway v1.10.0 CRDs"
helm template eg-crds oci://docker.io/envoyproxy/gateway-crds-helm \
  --version v1.10.0 \
  --set crds.gatewayAPI.enabled=true \
  --set crds.envoyGateway.enabled=true \
  | kubectl apply --force-conflicts --server-side -f -

echo "==> Installing Envoy Gateway v1.10.0 controller"
helm upgrade -i eg oci://docker.io/envoyproxy/gateway-helm \
  --version v1.10.0 \
  --namespace envoy-gateway-system \
  --create-namespace \
  -f https://raw.githubusercontent.com/theagentrouter/agent-router/v1.3.0/manifests/envoy-gateway-values.yaml
kubectl wait --timeout=2m -n envoy-gateway-system deployment/envoy-gateway --for=condition=Available

echo "==> Installing Agent Router v1.3.0 CRDs"
helm upgrade -i aieg-crd oci://docker.io/envoyproxy/ai-gateway-crds-helm \
  --version v1.3.0 \
  --namespace envoy-ai-gateway-system \
  --create-namespace

echo "==> Installing Agent Router v1.3.0 controller"
helm upgrade -i aieg oci://docker.io/envoyproxy/ai-gateway-helm \
  --version v1.3.0 \
  --namespace envoy-ai-gateway-system \
  --create-namespace
kubectl wait --timeout=2m -n envoy-ai-gateway-system deployment/ai-gateway-controller --for=condition=Available

echo "==> Deploying Redis + the quota-aware rate limit service"
kubectl apply -f manifests/00-redis-and-ratelimit.yaml
kubectl wait --timeout=2m -n redis-system deployment/redis --for=condition=Available
kubectl rollout restart deployment/envoy-ai-gateway-ratelimit -n envoy-gateway-system
kubectl rollout status deployment/envoy-ai-gateway-ratelimit -n envoy-gateway-system --timeout=2m

echo "==> Deploying the Gateway, fake upstream, and QuotaPolicy"
kubectl apply -f manifests/01-gateway-and-backend.yaml
kubectl wait --timeout=2m -n default deployment/quota-accuracy-testupstream --for=condition=Available
kubectl apply -f manifests/02-quota-policy.yaml

echo "==> Waiting for the Envoy Gateway data plane pod"
kubectl wait --timeout=2m -n envoy-gateway-system \
  -l gateway.envoyproxy.io/owning-gateway-name=quota-accuracy \
  --for=condition=Ready pod

echo
echo "==> Port-forward the gateway, then run scripts/demo.sh in another terminal:"
echo "    kubectl port-forward -n envoy-gateway-system svc/\$(kubectl get svc -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=quota-accuracy -o jsonpath='{.items[0].metadata.name}') 8888:80"
