#!/usr/bin/env bash
set -euo pipefail

# The local kind environment resolves each Gateway hostname to the Envoy
# Service in front of that Gateway, so pods reach https://<API hostname>.

script=scripts/kind-gateway-dns.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

gateway() { # name hostname...
  local name=$1
  shift
  jq -n --arg name "$name" --args '{metadata: {name: $name, namespace: "platform-orchestrator"},
    spec: {gatewayClassName: "envoy-gateway", listeners: [$ARGS.positional[] | {hostname: .}]}}' "$@"
}
service() { # name labels-json
  jq -n --arg name "$1" --argjson labels "$2" '{metadata: {name: $name, namespace: "envoy-gateway-system", labels: $labels}}'
}
cluster() { # gateways-json services-json
  jq -n --argjson gateways "$1" --argjson services "$2" '{gateways: {items: $gateways}, services: {items: $services}}'
}

api=$(gateway platform-orchestrator-api api.example.test api.example.test)
console=$(gateway platform-orchestrator-console console.example.test '*.apps.example.test')
merged=$(service envoy-envoy-gateway-1a2b '{"gateway.envoyproxy.io/owning-gatewayclass": "envoy-gateway"}')
own=$(service envoy-platform-orchestrator-api-3c4d \
  '{"gateway.envoyproxy.io/owning-gateway-name": "platform-orchestrator-api", "gateway.envoyproxy.io/owning-gateway-namespace": "platform-orchestrator"}')

# mergeGateways: every exact hostname, once, to the GatewayClass's one Service; wildcards are left out.
cluster "[$api, $console]" "[$merged]" | bash "$script" --plan >"$work/merged"
diff -u - "$work/merged" <<'EOF'
api.example.test envoy-envoy-gateway-1a2b.envoy-gateway-system.svc.cluster.local
console.example.test envoy-envoy-gateway-1a2b.envoy-gateway-system.svc.cluster.local
EOF

# A Gateway's own Service wins over the GatewayClass's.
cluster "[$api]" "[$merged, $own]" | bash "$script" --plan >"$work/own"
test "$(cat "$work/own")" = "api.example.test envoy-platform-orchestrator-api-3c4d.envoy-gateway-system.svc.cluster.local"

# A Gateway without a Service of its own or of its GatewayClass is an error,
# not a hostname left out.
other_class=$(service envoy-other-5e6f '{"gateway.envoyproxy.io/owning-gatewayclass": "other"}')
for services in "[]" "[$other_class]"; do
  if cluster "[$api]" "$services" | bash "$script" --plan >/dev/null 2>&1; then
    echo "a Gateway without its Envoy Service was planned" >&2
    exit 1
  fi
done

# kind's CoreDNS configuration.
cat >"$work/Corefile" <<'EOF'
.:53 {
    errors
    health {
       lameduck 5s
    }
    ready
    kubernetes cluster.local in-addr.arpa ip6.arpa {
       pods insecure
       fallthrough in-addr.arpa ip6.arpa
       ttl 30
    }
    forward . /etc/resolv.conf {
       max_concurrent 1000
    }
    cache 30
    loop
    reload
    loadbalance
}
EOF
bash "$script" --corefile "$work/merged" <"$work/Corefile" >"$work/patched"
# One rewrite per hostname in the main server block; the answer names the
# hostname asked for, which Go's resolver requires.
diff -u <(sed -n '1,3p' "$work/patched") - <<'EOF'
.:53 {
    rewrite name exact api.example.test envoy-envoy-gateway-1a2b.envoy-gateway-system.svc.cluster.local answer auto # platform-orchestrator gateway
    rewrite name exact console.example.test envoy-envoy-gateway-1a2b.envoy-gateway-system.svc.cluster.local answer auto # platform-orchestrator gateway
EOF
diff -u <(sed '2,3d' "$work/patched") "$work/Corefile"

# Running it again keeps one set of rewrites, for the Services of that run.
bash "$script" --corefile "$work/merged" <"$work/patched" | diff -u "$work/patched" -
bash "$script" --corefile "$work/own" <"$work/patched" >"$work/repatched"
test "$(grep -c 'rewrite name exact' "$work/repatched")" -eq 1
grep -q 'rewrite name exact api.example.test envoy-platform-orchestrator-api-3c4d' "$work/repatched"

# helmfile runs it after the chart only in the local environment.
grep -qx 'kindGatewayDNS: true' envs/local/state-values.yaml
if grep -q 'kindGatewayDNS' envs/default/state-values.yaml envs/production/state-values.yaml; then
  echo "kindGatewayDNS is set outside envs/local" >&2
  exit 1
fi
grep -q '{{- $kindGatewayDNS := .StateValues | get "kindGatewayDNS" false }}' helmfile.yaml.gotmpl
grep -A5 '{{- if $kindGatewayDNS }}' helmfile.yaml.gotmpl | grep -q '"scripts/kind-gateway-dns.sh"'
