#!/usr/bin/env bash

# The init response and later credentials are never written to the hook log.
set +x
set -euo pipefail
umask 077
unset BAO_TOKEN UNSEAL_KEY

NAMESPACE="openbao"
KEYS_FILE="${OPENBAO_KEYS_FILE:-openbao-keys.json}"
PENDING_KEYS="$KEYS_FILE.pending"
PLATFORM_NAMESPACE="platform-orchestrator"
DP_SA="platform-orchestrator-data-plane"
CP_SA="platform-orchestrator-control-plane"
AUDIENCE="platform-orchestrator"
FIRST_POD="openbao-0"

kubectl_args=(--namespace "$NAMESPACE")
if [[ -n ${1:-} ]]; then
  kubectl_args+=(--context "$1")
fi

# Keep the user's credential-plugin policy and exclude kuberc command
# defaults that could send a hook to a different cluster than Helm.
preferences=$(mktemp -d)
trap 'if [[ -f $preferences/kuberc ]]; then unlink "$preferences/kuberc"; fi; rmdir "$preferences"' EXIT
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
KUBERC=$(python3 -B "$script_dir/kubectl_preferences.py" "$preferences")
export KUBERC

kube() {
  kubectl "${kubectl_args[@]}" "$@"
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

bexec_on() {
  local pod="$1"; shift
  kube --request-timeout=12s exec "$pod" -- "$@"
}

bexec_token_on() {
  local pod="$1" command="$2"
  printf '%s\n' "$BAO_TOKEN" | kube --request-timeout=12s exec -i "$pod" -- sh -ec \
    'IFS= read -r BAO_TOKEN; export BAO_TOKEN; eval "$1"' sh "$command"
}

status_on() {
  local status rc=0
  status=$(bexec_on "$1" bao status -format=json 2>/dev/null) || rc=$?
  # OpenBao returns 2 for a sealed server. Transport and malformed responses
  # never authorize initialization or deletion.
  [[ $rc == 0 || $rc == 2 ]] || return 1
  jq -ec 'select((.initialized | type) == "boolean" and (.sealed | type) == "boolean")' <<<"$status"
}

wait_for_status() {
  local pod="$1" filter="$2" deadline=$((SECONDS + 180)) status
  while (( SECONDS < deadline )); do
    if status=$(status_on "$pod") && jq -e "$filter" >/dev/null <<<"$status"; then
      printf '%s\n' "$status"
      return 0
    fi
    sleep 3
  done
  printf 'ERROR: Timed out waiting for %s to report %s\n' "$pod" "$filter" >&2
  return 1
}

# Validate legacy key files as well as an interrupted init response. An existing
# complete file is authoritative. Open by descriptor so chmod cannot follow a
# symlink, then durably publish a completed init without replacing a key file.
check_keys() {
  python3 - "$1" "$KEYS_FILE" <<'PY'
import json
import os
import stat
import sys

source, target = sys.argv[1:]
try:
    with os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as file:
        info = os.fstat(file.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise ValueError
        os.fchmod(file.fileno(), 0o600)
        credentials = json.load(file)
        if not isinstance(credentials, dict):
            raise ValueError
        keys = credentials.get("unseal_keys_b64")
        token = credentials.get("root_token")
        if not isinstance(keys, list) or len(keys) != 1 or any(
            not isinstance(value, str) or not value or any(char.isspace() for char in value)
            for value in (keys[0], token)
        ):
            raise ValueError
        if source != target:
            os.fsync(file.fileno())
            os.link(source, target, follow_symlinks=False)
            directory = os.open(os.path.dirname(target) or ".", os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(directory)
                os.unlink(source)
                os.fsync(directory)
            finally:
                os.close(directory)
except (OSError, ValueError):
    sys.exit("ERROR: Cannot validate or save the OpenBao key file. See docs/openbao-recovery.md.")
PY
}

initial_status=$(wait_for_status "$FIRST_POD" true)
if jq -e '.initialized' >/dev/null <<<"$initial_status"; then
  if [[ ! -e $KEYS_FILE && ! -L $KEYS_FILE ]]; then
    [[ -e $PENDING_KEYS ]] || fail "OpenBao is initialized and $KEYS_FILE is missing. Restore your key file before continuing."
    check_keys "$PENDING_KEYS"
  fi
  echo "OpenBao is already initialized"
else
  if [[ -e $KEYS_FILE || -L $KEYS_FILE ]]; then
    fail "$FIRST_POD reports no data, but $KEYS_FILE belongs to an existing OpenBao. See docs/openbao-recovery.md."
  fi
  # Reserve a recovery file before sending a state-changing init request.
  # Keep it on every error: a complete response can be recovered on the next
  # run and a partial response must be investigated without attempting init.
  (set -o noclobber; : > "$PENDING_KEYS") 2>/dev/null ||
    fail "$PENDING_KEYS already exists. Check the interrupted initialization; see docs/openbao-recovery.md."
  echo "Initializing OpenBao on $FIRST_POD..."
  if ! bexec_on "$FIRST_POD" bao operator init -key-shares=1 -key-threshold=1 -format=json >"$PENDING_KEYS" 2>/dev/null; then
    fail "OpenBao initialization did not complete locally. Preserve $PENDING_KEYS and check the server state."
  fi
  check_keys "$PENDING_KEYS"
  echo "OpenBao initialized. Key file saved."
fi

check_keys "$KEYS_FILE"
UNSEAL_KEY=$(jq -er '.unseal_keys_b64[0]' "$KEYS_FILE")
BAO_TOKEN=$(jq -er '.root_token' "$KEYS_FILE")

unseal_pod() {
  local pod="$1" status
  status=$(wait_for_status "$pod" '.initialized == true')
  if jq -e '.sealed' >/dev/null <<<"$status"; then
    echo "Unsealing $pod..."
    if ! printf '%s' "$UNSEAL_KEY" | kube --request-timeout=12s exec -i "$pod" -- bao write -format=json sys/unseal key=- >/dev/null 2>&1; then
      fail "Unseal failed on $pod. Verify the key file and pod status."
    fi
    wait_for_status "$pod" '.initialized == true and .sealed == false' >/dev/null
  fi
  kube wait --for=condition=Ready "pod/$pod" --timeout=120s
}

# Helm does not wait for readiness before the hook. Wait for the StatefulSet
# controller to publish the revision for the spec Helm just installed.
generation=$(kube --request-timeout=15s get statefulset openbao -o jsonpath='{.metadata.generation}')
[[ $generation =~ ^[0-9]+$ ]] || fail "OpenBao StatefulSet generation is unavailable."
kube wait --for="jsonpath={.status.observedGeneration}=$generation" statefulset/openbao --timeout=120s
statefulset=$(kube --request-timeout=15s get statefulset openbao -o json)
[[ $(jq -er '.metadata.generation' <<<"$statefulset") == "$generation" ]] ||
  fail "OpenBao StatefulSet changed while setup was waiting. Restart setup after the other deployment completes."
replicas=$(jq -er '.spec.replicas | select(. >= 1)' <<<"$statefulset")
revision=$(jq -er '.status.updateRevision | select(length > 0)' <<<"$statefulset")
pods=()
for ((i = 0; i < replicas; i++)); do
  pod="openbao-$i"
  pods+=("$pod")
  unseal_pod "$pod"
done

# Find the active server from OpenBao itself. A follower's Kubernetes label can
# lag behind an election. Raft's server name is the pod hostname even when the
# raft node ID is generated rather than derived from the pod name.
wait_for_cluster() {
  local deadline=$((SECONDS + 180)) pod status raft
  while (( SECONDS < deadline )); do
    for pod in "${pods[@]}"; do
      status=$(status_on "$pod") || continue
      if ! jq -e '.initialized and (.sealed | not)' >/dev/null <<<"$status"; then
        continue
      fi
      if jq -e '.storage_type == "raft"' >/dev/null <<<"$status"; then
        jq -e '.is_self == true' >/dev/null <<<"$status" || continue
        raft=$(bexec_token_on "$pod" 'bao operator raft autopilot state -format=json' 2>/dev/null) || continue
        if jq -e --argjson replicas "$replicas" '
          .Healthy == true and (.Servers | length) == $replicas and
          all(.Servers[]; .Healthy == true) and
          (.Voters | length) >= (if $replicas == 1 then 1 else 3 end)
        ' >/dev/null <<<"$raft"; then
          printf '%s\n' "$pod"
          return 0
        fi
      elif [[ $replicas == 1 ]]; then
        printf '%s\n' "$pod"
        return 0
      fi
    done
    sleep 3
  done
  printf 'ERROR: OpenBao has no active, healthy server with safe quorum. Check raft membership and all replicas.\n' >&2
  return 1
}

# Restart one pod at a time and verify it has picked up the intended revision.
# Before every deletion, choose a standby if any still needs the upgrade.
while :; do
  active=$(wait_for_cluster)
  restart=
  for pod in "${pods[@]}"; do
    pod_revision=$(kube --request-timeout=15s get "pod/$pod" -o jsonpath='{.metadata.labels.controller-revision-hash}')
    [[ -n $pod_revision ]] || fail "Pod $pod has no StatefulSet revision."
    [[ $pod_revision != "$revision" ]] || continue
    restart=$pod
    [[ $pod == "$active" ]] || break
  done
  [[ -n $restart ]] || break
  echo "Restarting $restart..."
  kube delete pod "$restart" --timeout=180s
  unseal_pod "$restart"
  pod_revision=$(kube --request-timeout=15s get "pod/$restart" -o jsonpath='{.metadata.labels.controller-revision-hash}')
  [[ $pod_revision == "$revision" ]] || fail "$restart did not join the expected StatefulSet revision."
done

# A simultaneous Helm change must not make an older rollout report success.
[[ $(kube --request-timeout=15s get statefulset openbao -o jsonpath='{.metadata.generation}') == "$generation" ]] ||
  fail "OpenBao StatefulSet changed during setup. Restart setup after the other deployment completes."

# Configure only after auth is verified. A failed list is not an absent mount.
echo "Configuring OpenBao..."
mounts=$(bexec_token_on "$active" 'bao secrets list -format=json' 2>/dev/null) ||
  fail "Cannot read OpenBao mounts with the supplied administrative credentials."
auth=$(bexec_token_on "$active" 'bao auth list -format=json' 2>/dev/null) ||
  fail "Cannot read OpenBao auth methods with the supplied administrative credentials."
if ! jq -e 'has("secret/")' >/dev/null <<<"$mounts"; then
  bexec_token_on "$active" 'bao secrets enable -path=secret kv-v2'
  echo "Enabled KV-v2 engine"
fi
if ! jq -e 'has("transit/")' >/dev/null <<<"$mounts"; then
  bexec_token_on "$active" 'bao secrets enable -path=transit transit'
  echo "Enabled Transit engine"
fi
if ! jq -e 'has("kubernetes/")' >/dev/null <<<"$auth"; then
  bexec_token_on "$active" 'bao auth enable kubernetes'
  echo "Enabled Kubernetes auth"
fi

bexec_token_on "$active" "bao write auth/kubernetes/config \
  kubernetes_host=https://\$KUBERNETES_SERVICE_HOST:\$KUBERNETES_SERVICE_PORT \
  kubernetes_ca_cert=@/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
echo "Configured Kubernetes auth"

bexec_token_on "$active" "bao policy write orchestrator-control-plane - <<EOF
path \"secret/*\" {
  capabilities = [\"create\", \"read\", \"update\", \"delete\", \"list\"]
}
EOF"
echo "Created orchestrator-control-plane policy"

bexec_token_on "$active" "bao policy write orchestrator-data-plane - <<EOF
path \"secret/*\" {
  capabilities = [\"read\", \"list\"]
}
EOF"
echo "Created orchestrator-data-plane policy"

bexec_token_on "$active" "bao policy write orchestrator-data-plane-transit - <<EOF
path \"transit/*\" {
  capabilities = [\"create\", \"read\", \"update\", \"delete\", \"list\"]
}
EOF"
echo "Created orchestrator-data-plane-transit policy"

bexec_token_on "$active" "bao write auth/kubernetes/role/orchestrator-control-plane \
  bound_service_account_names=$CP_SA \
  bound_service_account_namespaces=$PLATFORM_NAMESPACE \
  policies=orchestrator-control-plane \
  audience=$AUDIENCE \
  ttl=1h"
echo "Created orchestrator-control-plane role"

bexec_token_on "$active" "bao write auth/kubernetes/role/orchestrator-data-plane \
  bound_service_account_names=$DP_SA \
  bound_service_account_namespaces=$PLATFORM_NAMESPACE \
  policies=orchestrator-data-plane,orchestrator-data-plane-transit \
  audience=$AUDIENCE \
  ttl=1h"
echo "Created orchestrator-data-plane role"

echo "OpenBao setup complete!"
