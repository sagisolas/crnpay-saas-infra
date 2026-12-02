#!/bin/bash
set -euo pipefail

k3d registry create registry.localhost --port 5050
echo "Creating cluster..."
k3d cluster create crnpay \
    --registry-use k3d-registry.localhost:5000 \
    --kubeconfig-update-default \
    --kubeconfig-switch-context
k3d cluster edit crnpay --port-add "8080:80@loadbalancer"
k3d cluster edit crnpay --port-add "8443:443@loadbalancer"

kubectl create namespace infra
kubectl create secret tls mkcert-ca -n infra --cert="$(mkcert -CAROOT)/rootCA.pem" --key="$(mkcert -CAROOT)/rootCA-key.pem"

echo "Installing FluxCD"
kubectl apply -f clusters/local/flux-system/gotk-components.yaml
kubectl -n flux-system wait deploy --all --for=condition=Available --timeout=5m
kubectl apply -f clusters/local/flux-system/gotk-sync.yaml