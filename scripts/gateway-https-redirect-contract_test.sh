#!/bin/sh
set -eu

# With TLS on (a Gateway's `https` flag), the chart serves the API, the Console,
# OIDC discovery and Keycloak over HTTPS only: every route attaches to the
# Gateway's `https` listener, and the `http` listener carries exactly one route,
# a 308 redirect to https. With `https` off, routes attach as before and nothing
# redirects.

chart=${1:-charts/platform-orchestrator}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

oidc='global.gatewayApi.oidc.hostname=oidc.example.test'
# Without HTTPS on the API gateway, admission must target another gateway (see the admission contract).
elsewhere='data-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL=https://auth.example.internal'
listeners() { # http https
  for gateway in backend frontend oidc keycloak; do
    printf -- '--set global.gatewayApi.%s.http=%s --set global.gatewayApi.%s.https=%s ' "$gateway" "$1" "$gateway" "$2"
  done
}
# shellcheck disable=SC2046
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners true true) >"$work/both"
# shellcheck disable=SC2046
helm template other "$chart" --namespace tenant-a --set-string "$oidc" $(listeners true true) >"$work/other"
# shellcheck disable=SC2046
helm template platform-orchestrator-east "$chart" --set-string "$oidc" $(listeners true true) >"$work/substring"
# shellcheck disable=SC2046
helm template other "$chart" --set-string "$oidc" $(listeners true true) \
  --set-string nameOverride=platform --set-string console.fullnameOverride=web --set-string keycloak.nameOverride=id \
  >"$work/name-override"
# shellcheck disable=SC2046
helm template other "$chart" --set-string "$oidc" $(listeners true true) \
  --set-string fullnameOverride=installation --set-string console.nameOverride=web --set-string keycloak.fullnameOverride=identity \
  --set console.service.port=9443 --set-string 'console.gatewayApi.route.matches[0].path.value=/ui' \
  --set-string 'console.gatewayApi.route.matches[0].path.type=PathPrefix' \
  --set-string 'console.gatewayApi.route.pluginUiOrigins[0]=https://plugin.example.test' >"$work/fullname-override"
# shellcheck disable=SC2046
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners true false) --set-string "$elsewhere" \
  >"$work/http-only"
# shellcheck disable=SC2046
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners false true) >"$work/https-only"
# shellcheck disable=SC2046
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners true true) \
  --set global.gatewayApi.useEnvoyGateway=false --set-string "$elsewhere" >"$work/no-envoy"
helm template other "$chart" --set keycloak.enabled=false >"$work/no-keycloak"
helm template other "$chart" --set-string global.gatewayApi.keycloak.hostname= >"$work/no-keycloak-host"
helm template other "$chart" --set global.gatewayApi.enabled=false --set-string "$elsewhere" >"$work/no-gateway"
if helm template other "$chart" --set global.gatewayApi.enabled=false --set-string "$elsewhere" \
  --set-string 'console.gatewayApi.route.pluginUiOrigins[0]=http://plugin.example.test' >"$work/rejected" 2>&1; then
  printf '%s\n' 'Expected invalid Console plugin origins to fail with Gateway API disabled' >&2
  exit 1
fi
grep -q 'console.gatewayApi.route.pluginUiOrigins entries must be exact HTTPS origins' "$work/rejected"

python3 - "$work" <<'PY'
import json
import subprocess
import sys

REDIRECT = [{"filters": [{"type": "RequestRedirect", "requestRedirect": {"scheme": "https", "statusCode": 308}}]}]


def documents(filename):
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", filename], timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def check(filename, http, https, envoy=True):
    items = documents(filename)
    gateways = {item["metadata"]["name"]: item["spec"]["listeners"] for item in items if item["kind"] == "Gateway"}
    routes = [item for item in items if item["kind"] == "HTTPRoute"]
    assert len(gateways) == 4, sorted(gateways)
    for gateway, gateway_listeners in gateways.items():
        attached = [(route, ref) for route in routes for ref in route["spec"]["parentRefs"] if ref["name"] == gateway]
        on_http = [route for route, ref in attached if ref.get("sectionName") == "http"]
        served = [(route, ref) for route, ref in attached if ref.get("sectionName") != "http"]
        assert served, f"{filename}: no route serves {gateway}"
        for route, ref in served:
            assert ref.get("sectionName") == ("https" if https else None), (filename, route["metadata"]["name"], ref)
            assert all(rule.get("backendRefs") for rule in route["spec"]["rules"]), route["metadata"]["name"]
        if http and https:
            assert len(on_http) == 1, (filename, gateway, [r["metadata"]["name"] for r in on_http])
            redirect = on_http[0]
            assert redirect["metadata"]["name"] == f"{gateway}-redirect", redirect["metadata"]["name"]
            assert redirect["spec"]["hostnames"] == [gateway_listeners[0]["hostname"]], redirect["spec"]
            assert redirect["spec"]["rules"] == REDIRECT, redirect["spec"]["rules"]
            # The API Gateway's ext-auth must not answer before the redirect: a route policy replaces it.
            policies = [item["spec"] for item in items if item["kind"] == "SecurityPolicy"
                        and item["spec"].get("targetRef", {}).get("name") == redirect["metadata"]["name"]]
            authenticates = any(item["kind"] == "SecurityPolicy" and item["spec"].get("extAuth")
                                and item["spec"].get("targetRef", {}).get("name") == gateway for item in items)
            expected = [{"targetRef": {"group": "gateway.networking.k8s.io", "kind": "HTTPRoute",
                                       "name": redirect["metadata"]["name"]},
                         "authorization": {"defaultAction": "Allow"}}] if authenticates else []
            assert policies == expected, (filename, gateway, policies)
            if gateway.endswith("-backend-gateway"):
                assert authenticates == envoy, f"{filename}: the API Gateway's ext-auth policy is {authenticates}"
        else:
            assert not on_http, (filename, gateway, [r["metadata"]["name"] for r in on_http])
    return {(item["kind"], item["metadata"]["name"]): item for item in items}


def check_frontend_targets(resources, gateway_prefix, console, keycloak, section="https"):
    console_route = resources["HTTPRoute", console]
    keycloak_route = resources["HTTPRoute", keycloak]
    for route, suffix in ((console_route, "frontend"), (keycloak_route, "keycloak")):
        gateway = resources["Gateway", f"{gateway_prefix}-{suffix}-gateway"]
        parent = {"name": gateway["metadata"]["name"]}
        if section:
            parent["sectionName"] = section
        assert route["spec"]["parentRefs"] == [parent], route["spec"]["parentRefs"]
        assert route["spec"]["hostnames"] == [gateway["spec"]["listeners"][0]["hostname"]]
    console_service = resources["Service", console]
    keycloak_server = resources["Keycloak", keycloak]
    assert console_route["metadata"]["labels"] == console_service["metadata"]["labels"]
    assert keycloak_route["metadata"]["labels"] == keycloak_server["metadata"]["labels"]
    assert console_route["spec"]["rules"][0]["backendRefs"] == [
        {"name": console, "port": console_service["spec"]["ports"][0]["port"]}]
    assert keycloak_route["spec"]["rules"][0]["backendRefs"] == [{"name": f"{keycloak}-service", "port": 8080}]


def assert_absent(filename, kind, name):
    assert not any(item["kind"] == kind and item["metadata"]["name"] == name
                   for item in documents(f"{work}/{filename}")), (filename, kind, name)


work = sys.argv[1]
for case, prefix, console, keycloak, http, https, envoy in (
        ("both", "platform-orchestrator", "platform-orchestrator-console", "platform-orchestrator-keycloak", True, True, True),
        ("other", "other-platform-orchestrator", "other-console", "other-keycloak", True, True, True),
        ("substring", "platform-orchestrator-east", "platform-orchestrator-east-console", "platform-orchestrator-east-keycloak", True, True, True),
        ("name-override", "other-platform", "web", "other-id", True, True, True),
        ("http-only", "platform-orchestrator", "platform-orchestrator-console", "platform-orchestrator-keycloak", True, False, True),
        ("https-only", "platform-orchestrator", "platform-orchestrator-console", "platform-orchestrator-keycloak", False, True, True),
        ("no-envoy", "platform-orchestrator", "platform-orchestrator-console", "platform-orchestrator-keycloak", True, True, False)):
    resources = check(f"{work}/{case}", http=http, https=https, envoy=envoy)
    check_frontend_targets(resources, prefix, console, keycloak, section="https" if https else None)

resources = check(f"{work}/fullname-override", http=True, https=True)
check_frontend_targets(resources, "installation", "other-web", "identity")
rule = resources["HTTPRoute", "other-web"]["spec"]["rules"][0]
assert rule["matches"] == [{"path": {"type": "PathPrefix", "value": "/ui"}}]
assert rule["backendRefs"][0]["port"] == 9443
headers = rule["filters"][0]["responseHeaderModifier"]["add"]
csp = next(header["value"] for header in headers if header["name"] == "Content-Security-Policy")
frame_sources = next(directive.split()[1:] for directive in csp.split(";") if directive.lstrip().startswith("frame-src "))
assert "https://plugin.example.test" in frame_sources, csp

for case in ("no-keycloak", "no-keycloak-host", "no-gateway"):
    assert_absent(case, "HTTPRoute", "other-keycloak")
assert_absent("no-gateway", "HTTPRoute", "other-console")
print("Gateway route targets, child overrides, listeners, and 308 redirects: PASS")
PY
