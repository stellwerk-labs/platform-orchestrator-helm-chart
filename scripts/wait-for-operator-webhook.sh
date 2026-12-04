#!/usr/bin/env bash
set -euo pipefail

if [[ ${STELLWERK_HELMFILE_SYNC:-} != 1 ]]; then
  printf 'Run this deployment with scripts/helmfile-sync.sh so Helm and the Collector probe share one kubeconfig.\n' >&2
  exit 1
fi

namespace=${1:?operator namespace is required}
context=${2:-}
kubectl=(kubectl --namespace "$namespace")
if [[ -n "$context" ]]; then
  kubectl+=(--context "$context")
fi

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT
deadline=$((SECONDS + 120))
request_timeout=15
while (( SECONDS + request_timeout <= deadline )); do
  # Operator v0.144.0 sets the upgradeStrategy default through its mutating webhook.
  if strategy=$("${kubectl[@]}" --request-timeout="${request_timeout}s" create --dry-run=server \
      -o jsonpath='{.spec.upgradeStrategy}' -f - 2>"$errors" <<'YAML'
apiVersion: opentelemetry.io/v1beta1
kind: OpenTelemetryCollector
metadata:
  generateName: otel-webhook-readiness-
spec:
  mode: daemonset
  config:
    receivers:
      otlp:
        protocols:
          grpc: {}
    exporters:
      debug: {}
    service:
      pipelines:
        traces:
          receivers: [otlp]
          exporters: [debug]
YAML
  ); then
    if [[ "$strategy" == automatic ]]; then
      printf 'OpenTelemetry Collector admission is ready in %s\n' "$namespace"
      exit 0
    fi
    failure='Collector dry-run did not receive the webhook default spec.upgradeStrategy=automatic'
  else
    failure=$(<"$errors")
    case "$failure" in
      'error: resource mapping not found for '*': no matches for kind "OpenTelemetryCollector" in version "opentelemetry.io/v1beta1"'*) ;;
      'Error from server (InternalError): '*'failed calling webhook "mopentelemetrycollectorbeta.kb.io": failed to call webhook:'*|\
      'Error from server (InternalError): '*'failed calling webhook "vopentelemetrycollectorcreateupdatebeta.kb.io": failed to call webhook:'*)
        case "$failure" in
          *'no endpoints available for service'*|*'connect: connection refused'*|\
          *'x509: certificate signed by unknown authority'*|*'context deadline exceeded'*) ;;
          *) printf '%s\n' "$failure" >&2; exit 1 ;;
        esac
        ;;
      *) printf '%s\n' "$failure" >&2; exit 1 ;;
    esac
  fi
  if (( SECONDS + 3 + request_timeout > deadline )); then
    break
  fi
  sleep 3
done

printf 'Timed out waiting for OpenTelemetry Collector admission in %s\n%s\n' "$namespace" "$failure" >&2
exit 1
