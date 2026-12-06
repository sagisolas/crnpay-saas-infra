#!/bin/bash
set -euo pipefail

k3d registry create registry.localhost --port 5050 || true
echo "Creating cluster..."
k3d cluster create crnpay \
    --registry-use k3d-registry.localhost:5000 \
    --kubeconfig-update-default \
    --kubeconfig-switch-context
k3d cluster edit crnpay --port-add "8080:80@loadbalancer"
k3d cluster edit crnpay --port-add "8443:443@loadbalancer"

kubectl create namespace infra
kubectl create secret generic sops-age -n flux-system --from-file=age.agekey=$HOME/.config/sops/age/keys.txt
kubectl create secret tls mkcert-ca -n infra --cert="$(mkcert -CAROOT)/rootCA.pem" --key="$(mkcert -CAROOT)/rootCA-key.pem"

echo "Installing Flux Operator"
helm install flux-operator oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator \
  --namespace flux-system \
  --create-namespace

kubectl apply -f flux-instance/local.yaml
