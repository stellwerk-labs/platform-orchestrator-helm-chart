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
if [[ ! $default =~ ^ghcr\.io/cloudnative-pg/postgresql:18\.[0-9]+-system-trixie@sha256:[0-9a-f]{64}$ ]]; then
  echo "The default image is not a pinned PostgreSQL 18: $default" >&2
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

# An older chart names no image. The operator must then not fall back to its own
# default, which has a higher major version.
if ! grep -qF 'POSTGRES_IMAGE_NAME: {{ (readFile "charts/platform-orchestrator/charts/cnpg-databases/values.yaml" | fromYaml).cluster.imageName }}' helmfile.yaml.gotmpl; then
  echo "The operator in helmfile.yaml.gotmpl does not use the image of the chart as its default" >&2
  exit 1
fi
