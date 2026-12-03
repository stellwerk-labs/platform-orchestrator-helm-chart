#!/usr/bin/env bash
# Resolve the hostnames of the chart's Gateways inside a local kind cluster.
#
# The Data Plane admits every Deployment through https://<API hostname>, so its
# pods must reach the API gateway under that name. On a laptop the names exist
# only in /etc/hosts. This adds one CoreDNS rewrite per Gateway listener
# hostname, to the Envoy Service in front of that Gateway, so the request
# hairpins into the cluster's own gateway:
#
#   pod --DNS--> CoreDNS: api.example.dev -> envoy-<...>.envoy-gateway-system.svc.cluster.local
#       --HTTPS--> Envoy Service :443 --> Gateway listener api.example.dev --> Core
#
# Usage:
#   kind-gateway-dns.sh NAMESPACE          patch CoreDNS for the Gateways in NAMESPACE
#                                          (helmfile runs it where kindGatewayDNS is set)
#   kind-gateway-dns.sh --plan             stdin: {"gateways": ..., "services": ...} as
#                                          kubectl prints them; prints "hostname service"
#   kind-gateway-dns.sh --corefile PLAN    stdin: a Corefile; prints it with the rewrites
set -euo pipefail

marker='# platform-orchestrator gateway'
envoy_namespace=${ENVOY_GATEWAY_NAMESPACE:-envoy-gateway-system}

# Each exact listener hostname of each Gateway, and the Envoy Service in front
# of that Gateway: its own Service, or with mergeGateways the one Service of
# its GatewayClass.
plan() {
  jq -r '
    .services.items as $services
    | [ .gateways.items[] as $gateway
        | ([ $services[] | select(.metadata.labels["gateway.envoyproxy.io/owning-gateway-name"] == $gateway.metadata.name
                                  and .metadata.labels["gateway.envoyproxy.io/owning-gateway-namespace"] == $gateway.metadata.namespace) ]
           + [ $services[] | select(.metadata.labels["gateway.envoyproxy.io/owning-gatewayclass"] == $gateway.spec.gatewayClassName) ])
          as $candidates
        | ($candidates[0] // error("no Envoy Service serves Gateway \($gateway.metadata.namespace)/\($gateway.metadata.name)"))
          as $service
        | $gateway.spec.listeners[] | select(.hostname and (.hostname | startswith("*") | not))
        | "\(.hostname) \($service.metadata.name).\($service.metadata.namespace).svc.cluster.local" ]
    | unique[]'
}

# The Corefile with one rewrite per planned hostname at the top of the main
# server block. Running it again replaces the earlier rewrites.
corefile() {
  awk -v marker="$marker" -v plan="$1" '
    BEGIN {
      while ((getline line < plan) > 0) {
        split(line, field, " ")
        rule[++rules] = "    rewrite name exact " field[1] " " field[2] " answer auto " marker
      }
    }
    index($0, marker) { next }
    { print }
    !done && /^\.:53[[:space:]]*\{/ { for (i = 1; i <= rules; i++) print rule[i]; done = 1 }
    END { if (!done) { print "the Corefile has no .:53 server block" > "/dev/stderr"; exit 1 } }'
}

apply() {
  local namespace=$1 patched current attempt errors
  planned=$(mktemp)
  trap 'rm -f "$planned" "$planned.err"' EXIT
  # Envoy Gateway creates the Service shortly after it accepts the Gateway.
  for attempt in $(seq 60); do
    if jq -n --argjson gateways "$(kubectl get gateways.gateway.networking.k8s.io -n "$namespace" -o json)" \
        --argjson services "$(kubectl get service -n "$envoy_namespace" -o json)" \
        '{gateways: $gateways, services: $services}' | plan >"$planned" 2>"$planned.err" && [ -s "$planned" ]; then
      break
    fi
    if [ "$attempt" -eq 60 ]; then
      errors=$(cat "$planned.err")
      echo "no Envoy Service serves the Gateways in $namespace${errors:+: $errors}" >&2
      return 1
    fi
    sleep 5
  done
  rm -f "$planned.err"
  current=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')
  patched=$(corefile "$planned" <<<"$current")
  if [ "$patched" != "$current" ]; then
    kubectl -n kube-system patch configmap coredns --type merge \
      -p "$(jq -n --arg corefile "$patched" '{data: {Corefile: $corefile}}')"
    kubectl -n kube-system rollout restart deployment/coredns
    kubectl -n kube-system rollout status deployment/coredns --timeout=180s
  fi
  sed 's/^/resolves /' "$planned"
}

case ${1:-} in
  --plan) plan ;;
  --corefile) corefile "${2:?--corefile needs the plan file}" ;;
  ''|-*) echo "usage: $0 NAMESPACE | --plan | --corefile PLAN" >&2; exit 2 ;;
  *) apply "$1" ;;
esac
