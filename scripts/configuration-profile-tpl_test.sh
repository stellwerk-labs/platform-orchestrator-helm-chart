#!/bin/sh
set -eu

# Configuration profile fields can follow other values: `enabled`, each
# setting, each pod annotation and each Secret name are rendered with tpl in
# the backend's scope, and the profile checks apply to the rendered result.

chart=${1:-charts/platform-orchestrator}
values=$(mktemp)
templated=$(mktemp)
disabled=$(mktemp)
refused=$(mktemp)
trap 'rm -f "$values" "$templated" "$disabled" "$refused"' EXIT

cat >"$values" <<'YAML'
global:
  gatewayApi:
    backend:
      hostname: api.example.com
data-plane:
  configurationProfiles:
    contract:
      enabled: '{{ .Values.global.certificates.createIssuer }}'
      config:
        CONTRACT_ORIGIN: "https://{{ .Values.global.gatewayApi.backend.hostname }}"
        CONTRACT_RELEASE: "{{ .Release.Name }}"
        CONTRACT_LITERAL: unchanged
      requiredConfig:
        - CONTRACT_RELEASE
      httpsOrigins:
        - CONTRACT_ORIGIN
      podAnnotations:
        checksum/contract: "{{ .Values.global.gatewayApi.backend.hostname | sha256sum }}"
      secretFiles:
        - name: contract-ca
          secretName: '{{ (index .Values.global.gatewayApi.backend.tls.certificateRefs 0).name }}'
          key: ca.crt
          mountPath: /etc/stellwerk/contract/ca.crt
YAML

helm template platform-orchestrator "$chart" -f "$values" >"$templated"
helm template platform-orchestrator "$chart" -f "$values" --set global.certificates.createIssuer=false >"$disabled"

# refuse MESSAGE ARGS... requires helm template to fail with MESSAGE.
refuse() {
  message=$1
  shift
  if helm template platform-orchestrator "$chart" -f "$values" "$@" >"$refused" 2>&1; then
    echo "configuration profile rendered without: $message" >&2
    exit 1
  fi
  grep -qF "$message" "$refused" || { cat "$refused" >&2; exit 1; }
}

refuse 'configurationProfiles.contract.enabled must render to true or false, not "yes"' \
  --set-string 'data-plane.configurationProfiles.contract.enabled=yes'
refuse 'configurationProfiles.contract.config.CONTRACT_ORIGIN must be an HTTPS origin' \
  --set-json 'data-plane.configurationProfiles.contract.config.CONTRACT_ORIGIN="http://{{ .Values.global.gatewayApi.backend.hostname }}"'
refuse 'configurationProfiles.contract.config.CONTRACT_ORIGIN is required' \
  --set-json 'data-plane.configurationProfiles.contract.config.CONTRACT_ORIGIN="{{ .Values.global.gatewayApi.oidc.hostname }}"'
refuse 'configurationProfiles.contract.config.CONTRACT_RELEASE is required' \
  --set-json 'data-plane.configurationProfiles.contract.config.CONTRACT_RELEASE="{{ .Values.global.gatewayApi.oidc.hostname }}"'
# Every pod annotation has one owner: two enabled profiles, or a profile and
# the backend's own podAnnotations, cannot set the same key.
refuse 'configurationProfiles.contract-twin.podAnnotations: checksum/contract is already set by configurationProfiles.contract' \
  --set-json 'data-plane.configurationProfiles.contract-twin={"enabled":true,"podAnnotations":{"checksum/contract":"x"}}'
refuse 'configurationProfiles.contract.podAnnotations: checksum/contract is already set by podAnnotations' \
  --set-json 'data-plane.podAnnotations={"checksum/contract":"x"}'
refuse 'podAnnotations: checksum/config is already set by the chart' \
  --set-json 'data-plane.podAnnotations={"checksum/config":"x"}'
refuse 'configurationProfiles.contract.secretFiles[contract-ca].secretName is required' \
  --set-json 'data-plane.configurationProfiles.contract.secretFiles[0].secretName="{{ .Values.global.gatewayApi.oidc.hostname }}"'

python3 - "$templated" "$disabled" <<'PY'
import re
import sys


def resource(filename, kind, name):
    with open(filename, encoding="utf-8") as stream:
        documents = stream.read().split("\n---")
    return next(
        document
        for document in documents
        if re.search(rf"^kind: {re.escape(kind)}$", document, re.M)
        and re.search(rf"^  name: {re.escape(name)}$", document, re.M)
    )


templated, disabled = sys.argv[1:]

# `enabled` renders "true": the profile's settings and Secret file are there,
# each setting rendered in the Data Plane's scope.
config = resource(templated, "ConfigMap", "platform-orchestrator-data-plane-config")
assert "CONTRACT_ORIGIN: https://api.example.com\n" in config, config
assert "CONTRACT_RELEASE: platform-orchestrator\n" in config, config
assert "CONTRACT_LITERAL: unchanged\n" in config, config
deployment = resource(templated, "Deployment", "platform-orchestrator-data-plane")
assert re.search(r"- name: contract-ca\n\s+mountPath: \"/etc/stellwerk/contract/ca.crt\"\n\s+subPath: secret-value", deployment), deployment
assert re.search(r"- name: contract-ca\n\s+secret:\n\s+secretName: api-platform-orchestrator-cert\n\s+items:\n\s+- key: ca.crt", deployment), deployment

annotations = re.search(r"^      annotations:\n((?:        .*\n)+)    spec:", deployment, re.M).group(1)
assert '        checksum/contract: d0c43d3885064d9aeb470214a914a43baec40e1d66dbd46375136b6ac15d2e63\n' in annotations, annotations

# `enabled` renders "false": the profile contributes nothing.
assert "CONTRACT_" not in resource(disabled, "ConfigMap", "platform-orchestrator-data-plane-config")
assert "contract" not in resource(disabled, "Deployment", "platform-orchestrator-data-plane")

# The other backends never see the Data Plane's profile.
for component in ("control-plane", "iam"):
    assert "CONTRACT_" not in resource(templated, "ConfigMap", f"platform-orchestrator-{component}-config")

print("Configuration profile templates: enabled, settings, pod annotations, Secret names, rendered checks: PASS")
PY
