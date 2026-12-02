#!/bin/sh
set -eu

# Ordinary Deployment admission is on by default: IAM provisions the Data
# Plane's admission principal from a token the chart generates, the Data Plane
# presents that token at the API hostname, and Core admits only that
# principal. Operators can bring their own principal or turn admission off.

chart=${1:-charts/platform-orchestrator}
identity=0199a0c1-1d6e-72f2-8000-00000000000a
defaults=$(mktemp)
hostname=$(mktemp)
operator=$(mktemp)
disabled=$(mktemp)
no_envoy=$(mktemp)
values=$(mktemp)
refused=$(mktemp)
trap 'rm -f "$defaults" "$hostname" "$operator" "$disabled" "$no_envoy" "$values" "$refused"' EXIT

helm template platform-orchestrator "$chart" >"$defaults"
helm template platform-orchestrator "$chart" --set-string global.gatewayApi.backend.hostname=api.example.com >"$hostname"

# An operator's own principal: its UUID for Core, its token and an
# authenticating gateway for the Data Plane, and no IAM provisioning.
cat >"$values" <<YAML
control-plane:
  configurationProfiles:
    deploymentAdmission:
      config:
        DEPLOYMENT_ADMISSION_IDENTITY: "$identity"
data-plane:
  configurationProfiles:
    deploymentAdmission:
      config:
        DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL: https://gateway.example.internal
      secretFiles:
        - name: deployment-admission-core-token
          secretName: dp-admission-token-v1
          key: core-bearer-token
          mountPath: /var/run/secrets/stellwerk/deployment-admission/core-bearer-token
iam:
  configurationProfiles:
    deploymentAdmission:
      enabled: false
YAML
helm template platform-orchestrator "$chart" -f "$values" >"$operator"
helm template platform-orchestrator "$chart" -f "$values" --set global.gatewayApi.useEnvoyGateway=false >"$no_envoy"
helm template platform-orchestrator "$chart" \
  --set control-plane.configurationProfiles.deploymentAdmission.enabled=false \
  --set data-plane.configurationProfiles.deploymentAdmission.enabled=false \
  --set iam.configurationProfiles.deploymentAdmission.enabled=false \
  --set global.gatewayApi.useEnvoyGateway=false >"$disabled"

# refuse MESSAGE ARGS... requires helm template to fail with MESSAGE.
refuse() {
  message=$1
  shift
  if helm template platform-orchestrator "$chart" "$@" >"$refused" 2>&1; then
    echo "deployment admission rendered without: $message" >&2
    exit 1
  fi
  grep -qF "$message" "$refused" || { cat "$refused" >&2; exit 1; }
}

refuse 'data-plane.configurationProfiles.deploymentAdmission sends its token to https://api.example.com, which authenticates it only with Envoy Gateway (global.gatewayApi.useEnvoyGateway: false)' \
  --set-string global.gatewayApi.backend.hostname=api.example.com --set global.gatewayApi.useEnvoyGateway=false
refuse 'configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_IDENTITY is required' \
  --set-string control-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_IDENTITY=
refuse 'configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL must be an HTTPS origin' \
  --set-string data-plane.configurationProfiles.deploymentAdmission.config.DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL=http://platform-orchestrator-control-plane:8080
refuse 'configurationProfiles.deploymentAdmission.secretFiles[deployment-admission-core-token].secretName is required' \
  --set-json 'data-plane.configurationProfiles.deploymentAdmission.secretFiles=[{"name":"deployment-admission-core-token","key":"k","mountPath":"/k"}]'

python3 - "$defaults" "$hostname" "$operator" "$no_envoy" "$disabled" "$identity" "$chart/values.yaml" <<'PY'
import re
import sys
import uuid


def resource(filename, kind, name):
    with open(filename, encoding="utf-8") as stream:
        documents = stream.read().split("\n---")
    return next(
        document
        for document in documents
        if re.search(rf"^kind: {re.escape(kind)}$", document, re.M)
        and re.search(rf"^  name: {re.escape(name)}$", document, re.M)
    )


def admission_config(filename, component):
    config = resource(filename, "ConfigMap", f"platform-orchestrator-{component}-config")
    return {key: value.strip('"')
            for key, value in re.findall(r"^  (DEPLOYMENT_ADMISSION_[A-Z_]+): (.*)$", config, re.M)}


def mounted(filename, component, name):
    """The Secret (name, key) and mount path of a profile's Secret file, if any."""
    deployment = resource(filename, "Deployment", f"platform-orchestrator-{component}")
    mount = re.search(rf"- name: {name}\n\s+mountPath: \"([^\"]+)\"\n\s+subPath: secret-value", deployment)
    volume = re.search(rf"- name: {name}\n\s+secret:\n\s+secretName: (\S+)\n\s+items:\n\s+- key: (\S+)", deployment)
    assert bool(mount) == bool(volume), (component, name)
    return (volume.group(1), volume.group(2), mount.group(1)) if mount else None


defaults, hostname, operator, no_envoy, disabled, identity, chart_values = sys.argv[1:]
dp_token = "/var/run/secrets/stellwerk/deployment-admission/core-bearer-token"
iam_token = "/var/run/secrets/stellwerk/deployment-admission/token"

# The admission principal's UUID is set in one place, values.yaml. Core starts
# only with the canonical UUID of a service identity (IAM sets the low bit
# pair 0b0010 in the version octet); until IAM publishes the well-known UUID
# this is a placeholder, and Core refuses every admission callback.
with open(chart_values, encoding="utf-8") as stream:
    principal = re.findall(r'^        DEPLOYMENT_ADMISSION_IDENTITY: "([^"]*)"$', stream.read(), re.M)
assert len(principal) == 1, principal
principal = principal[0]
assert str(uuid.UUID(principal)) == principal and uuid.UUID(principal).bytes[6] & 0b0010, principal

# Defaults: Core admits the IAM-provisioned principal; the Data Plane presents
# the generated token at the API hostname; IAM provisions from the same token.
assert admission_config(defaults, "control-plane") == {"DEPLOYMENT_ADMISSION_IDENTITY": principal}
assert admission_config(defaults, "data-plane") == {
    "DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL": "https://api.platform-orchestrator.local",
    "DEPLOYMENT_ADMISSION_CORE_BEARER_TOKEN_FILE": dp_token,
}, admission_config(defaults, "data-plane")
assert admission_config(hostname, "data-plane")["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"] == "https://api.example.com"
assert admission_config(defaults, "iam") == {"DEPLOYMENT_ADMISSION_TOKEN_FILE": iam_token}
assert mounted(defaults, "data-plane", "deployment-admission-core-token") == (
    "platform-orchestrator-secrets", "deploymentAdmissionToken", dp_token)
assert mounted(defaults, "iam", "deployment-admission-token") == (
    "platform-orchestrator-secrets", "deploymentAdmissionToken", iam_token)
assert "deployment-admission" not in resource(defaults, "Deployment", "platform-orchestrator-control-plane")
secret = resource(defaults, "Secret", "platform-orchestrator-secrets")
assert re.search(r'^  deploymentAdmissionToken: "[A-Za-z0-9]{64}"$', secret, re.M), "generated admission token"

# An operator's own principal wins everywhere, also without Envoy Gateway.
for filename in (operator, no_envoy):
    assert admission_config(filename, "control-plane") == {"DEPLOYMENT_ADMISSION_IDENTITY": identity}
    assert admission_config(filename, "data-plane")["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"] == "https://gateway.example.internal"
    assert mounted(filename, "data-plane", "deployment-admission-core-token") == (
        "dp-admission-token-v1", "core-bearer-token", dp_token)
    assert admission_config(filename, "iam") == {}
    assert mounted(filename, "iam", "deployment-admission-token") is None

# All three profiles off: no admission anywhere, as before chart 0.13.
for component in ("control-plane", "data-plane", "iam"):
    assert admission_config(disabled, component) == {}, component
    assert "deployment-admission" not in resource(disabled, "Deployment", f"platform-orchestrator-{component}"), component

print("Deployment admission: defaults, API hostname, operator principal, disabled, refusals: PASS")
PY
