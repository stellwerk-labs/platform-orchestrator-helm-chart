#!/usr/bin/env bash

set -euo pipefail

NAMESPACE="openbao"
KEYS_FILE="openbao-keys.json"
PLATFORM_NAMESPACE="platform-orchestrator"
DP_SA="platform-orchestrator-data-plane"
CP_SA="platform-orchestrator-control-plane"
AUDIENCE="platform-orchestrator"
LEADER_POD="openbao-0"

# Discover all openbao pods from the statefulset
discover_openbao_pods() {
  kubectl get pods -n "$NAMESPACE" -l app.kubernetes.io/name=openbao,component=server \
    -o jsonpath='{.items[*].metadata.name}'
}

bexec_on() {
  local pod="$1"; shift
  kubectl exec "$pod" -n "$NAMESPACE" -- sh -c "$1"
}

bexec_token_on() {
  local pod="$1"; shift
  kubectl exec "$pod" -n "$NAMESPACE" -- env BAO_TOKEN="$BAO_TOKEN" sh -c "$1"
}

# Waits until the status of a pod matches a jq filter. "bao status" exits with 2 while sealed.
wait_for_status() {
  local pod="$1" filter="$2"
  echo "Waiting for $pod to report $filter..."
  local i=0
  while [ $i -lt 60 ]; do
    if bexec_on "$pod" "bao status -format=json || true" 2>/dev/null | jq -e "$filter" >/dev/null; then
      return 0
    fi
    sleep 3
    i=$((i + 1))
  done
  echo "ERROR: Timed out waiting for $pod"
  return 1
}

# Wait for the leader pod first
wait_for_status "$LEADER_POD" 'has("sealed")'

# Initialize on openbao-0 if needed
if bexec_on "$LEADER_POD" "bao status -format=json 2>/dev/null || true" | jq -e '.initialized == true' >/dev/null 2>&1; then
  echo "OpenBao is already initialized"

  if [ ! -f "$KEYS_FILE" ]; then
    echo "WARNING: OpenBao is initialized but $KEYS_FILE not found. Skipping unseal, restart and configure."
    echo "If openbao is sealed, you must unseal it manually."
    exit 0
  fi
else
  if [ -e "$KEYS_FILE" ]; then
    echo "ERROR: $LEADER_POD reports no data, but $KEYS_FILE belongs to an existing OpenBao."
    echo "docs/releases/v0.14.0.md describes the recovery. For a new installation, move the file away first."
    exit 1
  fi

  echo "Initializing openbao on $LEADER_POD..."
  KEYS=$(kubectl exec "$LEADER_POD" -n "$NAMESPACE" -- bao operator init \
    -key-shares=1 \
    -key-threshold=1 \
    -format=json)
  echo "$KEYS" > "$KEYS_FILE"
  echo "OpenBao initialized. Keys saved to $KEYS_FILE"
fi

UNSEAL_KEY=$(jq -r '.unseal_keys_b64[0]' "$KEYS_FILE")
BAO_TOKEN=$(jq -r '.root_token' "$KEYS_FILE")

unseal_pod() {
  local pod="$1"
  local sealed
  sealed=$(bexec_on "$pod" "bao status -format=json 2>/dev/null || true" | jq -r '.sealed')
  if [ "$sealed" = "true" ]; then
    echo "Unsealing $pod..."
    kubectl exec "$pod" -n "$NAMESPACE" -- bao operator unseal "$UNSEAL_KEY"
    echo "$pod unsealed"
  else
    echo "$pod is already unsealed"
  fi
}

# Unseal the leader first
unseal_pod "$LEADER_POD"

# Wait and unseal remaining pods
OPENBAO_PODS=$(discover_openbao_pods)
for pod in $OPENBAO_PODS; do
  [ "$pod" = "$LEADER_POD" ] && continue
  wait_for_status "$pod" .initialized
  unseal_pod "$pod"
done

# The StatefulSet replaces only deleted pods. Restart those from an older revision, the active one last.
UPDATE_REVISION=$(kubectl get statefulset openbao -n "$NAMESPACE" -o jsonpath='{.status.updateRevision}')
for standby_only in "openbao-active!=true," ""; do
  OUTDATED_PODS=$(kubectl get pods -n "$NAMESPACE" \
    -l "${standby_only}app.kubernetes.io/name=openbao,component=server,controller-revision-hash!=$UPDATE_REVISION" \
    -o jsonpath='{.items[*].metadata.name}')
  for pod in $OUTDATED_PODS; do
    echo "Restarting $pod..."
    kubectl delete pod "$pod" -n "$NAMESPACE" --timeout=180s
    wait_for_status "$pod" 'has("sealed")'
    unseal_pod "$pod"
    kubectl wait --for=condition=Ready "pod/$pod" -n "$NAMESPACE" --timeout=120s
  done
done

# Configure openbao (openbao-0 forwards writes to the active pod, which it may still have to learn)
wait_for_status "$LEADER_POD" '.leader_address or .ha_enabled == false'
echo "Configuring openbao..."

if ! bexec_token_on "$LEADER_POD" "bao secrets list -format=json" | jq -e '."secret/"' >/dev/null 2>&1; then
  bexec_token_on "$LEADER_POD" "bao secrets enable -path=secret kv-v2"
  echo "Enabled KV-v2 engine"
else
  echo "KV-v2 engine already enabled"
fi

if ! bexec_token_on "$LEADER_POD" "bao secrets list -format=json" | jq -e '."transit/"' >/dev/null 2>&1; then
  bexec_token_on "$LEADER_POD" "bao secrets enable -path=transit transit"
  echo "Enabled Transit engine"
else
  echo "Transit engine already enabled"
fi

if ! bexec_token_on "$LEADER_POD" "bao auth list -format=json" | jq -e '."kubernetes/"' >/dev/null 2>&1; then
  bexec_token_on "$LEADER_POD" "bao auth enable kubernetes"
  echo "Enabled Kubernetes auth"
else
  echo "Kubernetes auth already enabled"
fi

bexec_token_on "$LEADER_POD" "bao write auth/kubernetes/config \
  kubernetes_host=https://\$KUBERNETES_SERVICE_HOST:\$KUBERNETES_SERVICE_PORT \
  kubernetes_ca_cert=@/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
echo "Configured Kubernetes auth"

bexec_token_on "$LEADER_POD" "bao policy write orchestrator-control-plane - <<EOF
path \"secret/*\" {
  capabilities = [\"create\", \"read\", \"update\", \"delete\", \"list\"]
}
EOF"
echo "Created orchestrator-control-plane policy"

bexec_token_on "$LEADER_POD" "bao policy write orchestrator-data-plane - <<EOF
path \"secret/*\" {
  capabilities = [\"read\", \"list\"]
}
EOF"
echo "Created orchestrator-data-plane policy"

bexec_token_on "$LEADER_POD" "bao policy write orchestrator-data-plane-transit - <<EOF
path \"transit/*\" {
  capabilities = [\"create\", \"read\", \"update\", \"delete\", \"list\"]
}
EOF"
echo "Created orchestrator-data-plane-transit policy"

bexec_token_on "$LEADER_POD" "bao write auth/kubernetes/role/orchestrator-control-plane \
  bound_service_account_names=$CP_SA \
  bound_service_account_namespaces=$PLATFORM_NAMESPACE \
  policies=orchestrator-control-plane \
  audience=$AUDIENCE \
  ttl=1h"
echo "Created orchestrator-control-plane role"

bexec_token_on "$LEADER_POD" "bao write auth/kubernetes/role/orchestrator-data-plane \
  bound_service_account_names=$DP_SA \
  bound_service_account_namespaces=$PLATFORM_NAMESPACE \
  policies=orchestrator-data-plane,orchestrator-data-plane-transit \
  audience=$AUDIENCE \
  ttl=1h"
echo "Created orchestrator-data-plane role"

echo "OpenBao setup complete!"
