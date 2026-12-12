#!/bin/sh
set -eu

chart=${1:-charts/platform-orchestrator}
rendered=$(mktemp)
trap 'rm -f "$rendered"' EXIT

helm template platform-orchestrator "$chart" --namespace platform-orchestrator >"$rendered"
grep -q 'RUNNER_GATEWAY_INTERNAL_URL: http://platform-orchestrator-runner-gateway.platform-orchestrator.svc:8080/runner-gateway' "$rendered"

# The gateway asks the Data Plane's Service for job Runner legacy receipts,
# under whatever name that Service gets.
authority() {
  grep -A1 -- '- name: RUNNER_GATEWAY_DEPLOYMENT_AUTHORITY_DP_URL' "$rendered" | sed -n 's/^ *value: //p'
}
test "$(authority)" = '"http://platform-orchestrator-data-plane:8080"'
helm template other "$chart" --namespace tenant-a >"$rendered"
test "$(authority)" = '"http://other-data-plane:8080"'
grep -qx '  name: other-data-plane' "$rendered"
helm template platform-orchestrator "$chart" --set-string data-plane.fullnameOverride=deployments >"$rendered"
test "$(authority)" = '"http://deployments:8080"'

helm template platform-orchestrator "$chart" \
  --set-string global.config.NATS_URL=nats://contract-nats:4222 \
  --set-string data-plane.config.RUNNER_GATEWAY_URL=https://public.example.test/runner-gateway \
  --set-string data-plane.config.RUNNER_GATEWAY_INTERNAL_URL=http://internal-gateway:8080/runner-gateway \
  >"$rendered"

grep -q 'RUNNER_GATEWAY_URL: https://public.example.test/runner-gateway' "$rendered"
grep -q 'RUNNER_GATEWAY_INTERNAL_URL: http://internal-gateway:8080/runner-gateway' "$rendered"
grep -q 'name: platform-orchestrator-runner-gateway' "$rendered"
grep -q 'value: "nats://contract-nats:4222"' "$rendered"
grep -q 'value: /runner-gateway' "$rendered"
grep -q 'defaultAction: Allow' "$rendered"

gateway_deployments=$(grep -c 'app.kubernetes.io/component: runner-gateway' "$rendered")
if [ "$gateway_deployments" -lt 2 ]; then
  echo "runner gateway Deployment and Service were not rendered" >&2
  exit 1
fi
