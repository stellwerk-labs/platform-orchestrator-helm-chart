#!/bin/sh
set -eu

# The native agent path: the chart generates the pipeline signing key and the
# Data Plane signs agent commands with it, unless an operator brings a key.

chart=${1:-charts/platform-orchestrator}
defaults=$(mktemp)
operator=$(mktemp)
disabled=$(mktemp)
key=$(mktemp)
refused=$(mktemp)
own_key=$(mktemp)
trap 'rm -f "$defaults" "$operator" "$disabled" "$key" "$refused" "$own_key"' EXIT

# own_key SECRET writes values that bring an operator's signing key Secret.
own_key() {
  cat >"$own_key" <<YAML
data-plane:
  configurationProfiles:
    pipelineSigning:
      secretFiles:
        - name: pipeline-signing-key
          secretName: "$1"
          key: signing-key.pem
          mountPath: /var/run/secrets/stellwerk/pipeline/signing-key.pem
YAML
}

helm template platform-orchestrator "$chart" >"$defaults"
own_key agent-signing-v1
helm template platform-orchestrator "$chart" -f "$own_key" >"$operator"
helm template platform-orchestrator "$chart" --set data-plane.configurationProfiles.pipelineSigning.enabled=false >"$disabled"

# The generated key is an Ed25519 private key in PKCS#8 PEM.
yq 'select(.kind == "Secret" and .metadata.name == "platform-orchestrator-secrets") | .stringData.pipelineSigningKey' \
  "$defaults" >"$key"
head -n 1 "$key" | grep -qx -- '-----BEGIN PRIVATE KEY-----' ||
  { echo "pipeline signing key is not a PKCS#8 PEM" >&2; exit 1; }
openssl pkey -in "$key" -noout -text | head -n 1 | grep -qx 'ED25519 Private-Key:' ||
  { echo "pipeline signing key is not an Ed25519 key" >&2; exit 1; }

own_key ""
if helm template platform-orchestrator "$chart" -f "$own_key" >"$refused" 2>&1; then
  echo "pipeline signing rendered without a Secret" >&2
  exit 1
fi
grep -qF 'configurationProfiles.pipelineSigning.secretFiles[pipeline-signing-key].secretName is required' "$refused" ||
  { cat "$refused" >&2; exit 1; }

python3 - "$defaults" "$operator" "$disabled" <<'PY'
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


def signing_key(filename):
    """The Data Plane's key setting and the Secret (name, key) mounted at that path, if any."""
    config = resource(filename, "ConfigMap", "platform-orchestrator-data-plane-config")
    deployment = resource(filename, "Deployment", "platform-orchestrator-data-plane")
    setting = re.search(r"^  PIPELINE_SIGNING_KEY_FILE: (\S+)$", config, re.M)
    mount = re.search(r"- name: pipeline-signing-key\n\s+mountPath: \"([^\"]+)\"\n\s+subPath: secret-value\n\s+readOnly: true",
                      deployment)
    volume = re.search(r"- name: pipeline-signing-key\n\s+secret:\n\s+secretName: (\S+)\n\s+items:\n\s+- key: (\S+)",
                       deployment)
    if not (setting or mount or volume):
        return None
    assert setting and mount and setting.group(1) == mount.group(1), (setting, mount)
    return setting.group(1), volume.group(1), volume.group(2)


defaults, operator, disabled = sys.argv[1:]
path = "/var/run/secrets/stellwerk/pipeline/signing-key.pem"
assert signing_key(defaults) == (path, "platform-orchestrator-secrets", "pipelineSigningKey"), signing_key(defaults)
assert signing_key(operator) == (path, "agent-signing-v1", "signing-key.pem"), signing_key(operator)
assert signing_key(disabled) is None, signing_key(disabled)
for component in ("control-plane", "iam"):
    assert "PIPELINE_SIGNING" not in resource(defaults, "ConfigMap", f"platform-orchestrator-{component}-config")
    assert "pipeline-signing-key" not in resource(defaults, "Deployment", f"platform-orchestrator-{component}")

print("Agent path: generated signing key, Data Plane mount, operator key, disabled, refusal: PASS")
PY
