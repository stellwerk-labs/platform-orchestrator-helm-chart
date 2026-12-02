#!/bin/sh
set -eu

# Header hygiene: with Envoy Gateway, every Gateway that fronts the Core
# backends (the API gateway and the optional OIDC gateway) removes the
# request header Po-Org-Id before routing.

chart=${1:-charts/platform-orchestrator}
defaults=$(mktemp)
other=$(mktemp)
no_envoy=$(mktemp)
trap 'rm -f "$defaults" "$other" "$no_envoy"' EXIT

oidc='global.gatewayApi.oidc.hostname=oidc.example.test'
helm template platform-orchestrator "$chart" --set-string "$oidc" >"$defaults"
helm template other "$chart" --namespace tenant-a --set-string "$oidc" >"$other"
# Without Envoy Gateway, admission must target another gateway (see the admission contract).
helm template platform-orchestrator "$chart" --set-string "$oidc" --set global.gatewayApi.useEnvoyGateway=false \
  --set-string data-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL=https://auth.example.internal \
  >"$no_envoy"

python3 - "$defaults" "$other" "$no_envoy" <<'PY'
import json
import subprocess
import sys


def documents(filename):
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", filename], timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def hygiene(filename):
    """Each ClientTrafficPolicy as (its targets, the headers it removes early)."""
    return {item["metadata"]["name"]: (item["spec"]["targetRefs"], item["spec"]["headers"])
            for item in documents(filename) if item["kind"] == "ClientTrafficPolicy"}


def gateways(filename):
    return {item["metadata"]["name"] for item in documents(filename) if item["kind"] == "Gateway"}


defaults, other, no_envoy = sys.argv[1:]
for filename, fullname in ((defaults, "platform-orchestrator"), (other, "other-platform-orchestrator")):
    fronting = {f"{fullname}-backend-gateway", f"{fullname}-oidc-gateway"}
    assert fronting <= gateways(filename), gateways(filename)
    expected = {name: ([{"group": "gateway.networking.k8s.io", "kind": "Gateway", "name": name}],
                       {"earlyRequestHeaders": {"remove": ["Po-Org-Id"]}})
                for name in fronting}
    assert hygiene(filename) == expected, hygiene(filename)
assert hygiene(no_envoy) == {}, hygiene(no_envoy)
print("Gateway header hygiene: API and OIDC gateways, other release name, without Envoy Gateway: PASS")
PY
