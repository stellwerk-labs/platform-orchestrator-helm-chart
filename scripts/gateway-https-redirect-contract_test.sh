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
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners true false) --set-string "$elsewhere" \
  >"$work/http-only"
# shellcheck disable=SC2046
helm template platform-orchestrator "$chart" --set-string "$oidc" $(listeners false true) >"$work/https-only"

python3 - "$work" <<'PY'
import json
import subprocess
import sys

REDIRECT = [{"filters": [{"type": "RequestRedirect", "requestRedirect": {"scheme": "https", "statusCode": 308}}]}]


def documents(filename):
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", filename], timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def check(filename, http, https, only=None):
    items = documents(filename)
    gateways = {item["metadata"]["name"]: item["spec"]["listeners"] for item in items if item["kind"] == "Gateway"}
    routes = [item for item in items if item["kind"] == "HTTPRoute"]
    assert len(gateways) == 4, sorted(gateways)
    for gateway, gateway_listeners in gateways.items():
        if only and not gateway.endswith(only):
            continue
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
        else:
            assert not on_http, (filename, gateway, [r["metadata"]["name"] for r in on_http])


work = sys.argv[1]
check(f"{work}/both", http=True, https=True)
# The Console and Keycloak routes name their Gateway after the release, not the chart's full name, so under
# another release name only the API and OIDC Gateways have routes.
check(f"{work}/other", http=True, https=True, only=("-backend-gateway", "-oidc-gateway"))
check(f"{work}/http-only", http=True, https=False)
check(f"{work}/https-only", http=False, https=True)
print("HTTPS-only gateways: routes on https, one 308 redirect on http, other release name, http only, https only: PASS")
PY
