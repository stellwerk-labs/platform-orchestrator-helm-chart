#!/usr/bin/env bash
set -euo pipefail

# CloudNativePG upgrades the data as soon as the image has a higher major
# version, and it cannot go back. The default must therefore stay on the major
# version that installations run.

image() {
  helm template platform-orchestrator charts/platform-orchestrator \
    --show-only charts/cnpg-databases/templates/cluster.yaml "$@" | sed -n 's/^  imageName: //p'
}

default=$(image)
if [[ ! $default =~ ^ghcr\.io/cloudnative-pg/postgresql:18\.[0-9]+-standard-trixie@sha256:[0-9a-f]{64}$ ]]; then
  echo "The Core default must use a pinned PostgreSQL 18 Standard image: $default" >&2
  exit 1
fi

own=registry.example.com/postgresql:18.6
if [ "$(image --set cnpg-databases.cluster.imageName=$own)" != "$own" ]; then
  echo "cnpg-databases.cluster.imageName does not reach the Cluster" >&2
  exit 1
fi

catalog=$(helm template platform-orchestrator charts/platform-orchestrator \
  --show-only charts/cnpg-databases/templates/cluster.yaml \
  --set cnpg-databases.cluster.imageCatalogRef.apiGroup=postgresql.cnpg.io \
  --set cnpg-databases.cluster.imageCatalogRef.kind=ClusterImageCatalog \
  --set cnpg-databases.cluster.imageCatalogRef.name=custom-pg \
  --set cnpg-databases.cluster.imageCatalogRef.major=17)
grep -q '^  imageCatalogRef:$' <<<"$catalog"
grep -q '^    major: 17$' <<<"$catalog"
if grep -q '^  imageName:' <<<"$catalog"; then
  echo 'An image catalog reference must replace, not accompany, a direct image name' >&2
  exit 1
fi
grep -q '^      log_statement: "none"$' <<<"$catalog"

# New clusters without an explicit image can still use the operator's native
# Barman integration. The default must also keep old charts on PostgreSQL 18.
operator_image=$(sed -n 's/^ *POSTGRES_IMAGE_NAME: //p' helmfile.yaml.gotmpl)
if [[ ! $operator_image =~ ^ghcr\.io/cloudnative-pg/postgresql:18\.[0-9]+-system-trixie@sha256:[0-9a-f]{64}$ ]]; then
  echo "The operator default must use a pinned Barman-capable PostgreSQL 18 System image: $operator_image" >&2
  exit 1
fi
