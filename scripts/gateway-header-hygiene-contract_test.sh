#!/bin/sh
set -eu

# Header hygiene: every rule of every route to the Control Plane, the Data
# Plane (including its OIDC route), IAM and the runner gateway removes the
# request header Po-Org-Id, which no product component sends. A route filter
# applies on each listener the route attaches to, HTTP and HTTPS, with or
# without Envoy Gateway.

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

HYGIENE = {"type": "RequestHeaderModifier", "requestHeaderModifier": {"remove": ["Po-Org-Id"]}}


def documents(filename):
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", filename], timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def rules_by_route(filename, services):
    """The rules of each HTTPRoute that sends traffic to one of SERVICES."""
    return {item["metadata"]["name"]: item["spec"]["rules"] for item in documents(filename)
            if item["kind"] == "HTTPRoute"
            and any(ref["name"] in services for rule in item["spec"]["rules"] for ref in rule.get("backendRefs", []))}


defaults, other, no_envoy = sys.argv[1:]
# The backends' Services take the release name; the runner gateway's takes the chart's full name.
for filename, release, fullname in ((defaults, "platform-orchestrator", "platform-orchestrator"),
                                    (other, "other", "other-platform-orchestrator"),
                                    (no_envoy, "platform-orchestrator", "platform-orchestrator")):
    backends = {f"{release}-{name}" for name in ("control-plane", "data-plane", "iam")} | {f"{fullname}-runner-gateway"}
    routes = rules_by_route(filename, backends)
    assert set(routes) == backends | {f"{release}-data-plane-oidc"}, sorted(routes)
    for name, rules in routes.items():
        for rule in rules:
            # Gateway API allows one RequestHeaderModifier per rule.
            modifiers = [item for item in rule.get("filters", []) if item["type"] == "RequestHeaderModifier"]
            assert modifiers == [HYGIENE], (filename, name, rule)
    assert not [item for item in documents(filename) if item["kind"] == "ClientTrafficPolicy"], filename
print("Gateway header hygiene: every rule to the Core backends and the runner gateway, other release name, "
      "without Envoy Gateway: PASS")
PY
