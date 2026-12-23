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
