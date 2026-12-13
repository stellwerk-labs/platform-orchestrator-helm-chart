#!/bin/sh
set -eu

# The native agent path: the chart generates the pipeline signing key and the
# Data Plane signs agent commands with it, unless an operator brings a key.
# The install notes tell an operator what to give an agent.

chart=${1:-charts/platform-orchestrator}
defaults=$(mktemp)
operator=$(mktemp)
disabled=$(mktemp)
key=$(mktemp)
refused=$(mktemp)
own_key=$(mktemp)
notes=$(mktemp)
trap 'rm -f "$defaults" "$operator" "$disabled" "$key" "$refused" "$own_key" "$notes"' EXIT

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

# notes ARGS... renders the install notes; a client-side dry run contacts no cluster.
notes() {
  KUBECONFIG=/dev/null helm install --dry-run=client platform-orchestrator "$chart" \
    --namespace platform-orchestrator "$@" | sed -n '/^NOTES:$/,$p' >"$notes"
}
# has LINE requires the notes to contain LINE; lacks LINE requires them not to.
has() { grep -qxF -- "$1" "$notes" || { cat "$notes" >&2; echo "notes lack: $1" >&2; exit 1; }; }
lacks() { ! grep -qF -- "$1" "$notes" || { cat "$notes" >&2; echo "notes unexpectedly show: $1" >&2; exit 1; }; }

ca_command="    kubectl -n platform-orchestrator get secret platform-orchestrator-issuer-ca -o jsonpath='{.data.ca\\.crt}' | base64 -d > gateway-ca.crt"
derive='base64 -d | openssl pkey -pubout -outform DER | tail -c 32 | base64'
notes --set-string global.gatewayApi.backend.hostname=api.example.com
has '  The runner gateway URL: https://api.example.com/runner-gateway'
has "$ca_command"
has "    kubectl -n platform-orchestrator get secret platform-orchestrator-secrets -o jsonpath='{.data.pipelineSigningKey}' | $derive"
lacks 'Deployment admission is off'

# The notes' derivation turns the generated key into the agent's verification
# key: the base64 of the raw 32-byte Ed25519 public key.
verification_key=$(openssl pkey -in "$key" -pubout -outform DER | tail -c 32 | base64)
test "$(printf '%s' "$verification_key" | base64 -d | wc -c)" -eq 32
openssl pkey -in "$key" -pubout -outform DER | head -c 12 | od -An -tx1 | tr -d ' \n' | grep -qx '302a300506032b6570032100' ||
  { echo "the derived key is not an Ed25519 public key" >&2; exit 1; }

own_key agent-signing-v1
notes -f "$own_key"
has "    kubectl -n platform-orchestrator get secret agent-signing-v1 -o jsonpath='{.data.signing-key\\.pem}' | $derive"

notes --set global.certificates.issuer.type=ca
has "    kubectl -n platform-orchestrator get secret api-platform-orchestrator-cert -o jsonpath='{.data.ca\\.crt}' | base64 -d > gateway-ca.crt"

notes --set global.certificates.issuer.type=acme \
  --set data-plane.configurationProfiles.pipelineSigning.enabled=false \
  --set data-plane.configurationProfiles.deploymentAdmission.enabled=false
has '  The runner gateway URL: https://api.platform-orchestrator.local/runner-gateway'
lacks 'ca.crt'
lacks 'openssl pkey'
has 'Deployment admission is off, so native agents cannot deploy.'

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
