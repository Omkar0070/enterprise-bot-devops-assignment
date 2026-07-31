#!/usr/bin/env bash
# setup.sh — One-command end-to-end setup for the demo service.
#
# Prerequisites: docker, kind, kubectl, helm
# Idempotent: safe to run multiple times.
set -euo pipefail

CLUSTER_NAME="demo"
RELEASE_NAME="demo"
NAMESPACE="demo"
IMAGE_NAME="demo-service"
IMAGE_TAG="latest"

echo "==> Checking prerequisites..."
for cmd in docker kind kubectl helm; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "ERROR: $cmd is required but not found in PATH."
    exit 1
  fi
done

# ── 1. Create (or reuse) a kind cluster ──────────────────────────
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  echo "==> Kind cluster '$CLUSTER_NAME' already exists — reusing."
else
  echo "==> Creating kind cluster '$CLUSTER_NAME'..."
  cat <<EOF | kind create cluster --name "$CLUSTER_NAME" --config=-
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 80
        hostPort: 80
        protocol: TCP
      - containerPort: 443
        hostPort: 443
        protocol: TCP
EOF
fi

# Point kubectl at the kind cluster
kubectl cluster-info --context "kind-${CLUSTER_NAME}" >/dev/null 2>&1 \
  || kubectl config use-context "kind-${CLUSTER_NAME}"

# ── 2. Install ingress-nginx ─────────────────────────────────────
echo "==> Labeling control-plane node for ingress..."
kubectl label node "${CLUSTER_NAME}-control-plane" ingress-ready=true --overwrite

echo "==> Installing ingress-nginx controller..."
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.0/deploy/static/provider/kind/deploy.yaml

echo "==> Waiting for ingress-nginx controller to be ready..."
kubectl wait --namespace ingress-nginx \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=180s

# Also wait for the admission webhook deployment to be available
kubectl wait --namespace ingress-nginx \
  --for=condition=Available deployment/ingress-nginx-controller \
  --timeout=180s

# Give the webhook a moment to register
sleep 5

# ── 3. Build image and load into kind ────────────────────────────
echo "==> Building Docker image '${IMAGE_NAME}:${IMAGE_TAG}'..."
docker build -t "${IMAGE_NAME}:${IMAGE_TAG}" ./service

echo "==> Loading image into kind cluster..."
kind load docker-image "${IMAGE_NAME}:${IMAGE_TAG}" --name "$CLUSTER_NAME"

# ── 4. Deploy with Helm ──────────────────────────────────────────
echo "==> Creating namespace '${NAMESPACE}' (if not exists)..."
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

echo "==> Installing/upgrading Helm release '${RELEASE_NAME}'..."
helm upgrade --install "$RELEASE_NAME" ./chart \
  --namespace "$NAMESPACE" \
  --set image.repository="$IMAGE_NAME" \
  --set image.tag="$IMAGE_TAG" \
  --set image.pullPolicy=Never \
  --wait --timeout 120s

echo ""
echo "==> Setup complete!"
echo ""
echo "Verify the service:"
echo "  kubectl get pods -n $NAMESPACE"
echo "  kubectl get ingress -n $NAMESPACE"
echo ""
echo "Test through ingress (add '127.0.0.1 demo.local' to /etc/hosts first):"
echo "  curl http://demo.local/"
echo "  curl http://demo.local/healthz"
echo ""
echo "Or test via port-forward:"
echo "  kubectl port-forward -n $NAMESPACE svc/${RELEASE_NAME}-${IMAGE_NAME} 8080:80 &"
echo "  curl http://localhost:8080/"
