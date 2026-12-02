#!/usr/bin/env bash
set -euo pipefail

REPOSITORY="localhost:5050/infra/crnpay-infra"
TAG="latest"
KUBE_CONTEXT="k3d-crnpay"

cd "$(git rev-parse --show-toplevel)"

flux push artifact "oci://${REPOSITORY}:${TAG}" \
  --path=. \
  --source="$(git config --get remote.origin.url || echo local)" \
  --revision="$(git branch --show-current)@sha1:$(git rev-parse HEAD)"

flux reconcile kustomization flux-system --with-source --context="${KUBE_CONTEXT}"
