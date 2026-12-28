#!/bin/sh
set -eu

chart=${1:-charts/platform-orchestrator}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rendered=$work/rendered.yaml

fail() {
  echo "$*" >&2
  exit 1
}

helm template platform-orchestrator "$chart" >"$rendered"

# Helm alone manages the bootstrap Job. With a TTL, Kubernetes deletes a Job
# that is still part of the release, and `helm upgrade --wait` or
# `helm rollback --wait` then fails on the missing Job.
if grep -q 'ttlSecondsAfterFinished' "$rendered"; then
  fail "the NATS bootstrap Job must not expire: Helm manages its lifecycle"
fi

# A Job's pod template is immutable, and Helm patches a Job that keeps its
# name. So the name must change whenever the rendered spec changes, and it
# must stay when nothing in the spec changes (no needless reruns).
render_job() { # render_job <variant> <chart> [helm template args...]
  variant=$1 source=$2
  shift 2
  helm template platform-orchestrator "$source" --show-only templates/nats-bootstrap-job.yaml "$@" >"$work/$variant.yaml"
  grep -q '^kind: Job$' "$work/$variant.yaml" || fail "$variant: no bootstrap Job rendered"
  if grep -q 'ttlSecondsAfterFinished' "$work/$variant.yaml"; then
    fail "$variant: the NATS bootstrap Job must not expire"
  fi
  sed -n 's/^  name: //p' "$work/$variant.yaml" >"$work/$variant.name"
  sed -n '/^spec:$/,$p' "$work/$variant.yaml" >"$work/$variant.spec"
}

# Every chart version runs the bootstrap again.
cp -R "$chart" "$work/next-chart"
sed 's/^version: .*/version: 99.0.0-contract/' "$chart/Chart.yaml" >"$work/next-chart/Chart.yaml"

render_job default "$chart"
render_job unrelated "$chart" --set runnerGateway.replicaCount=3 --set iam.replicaCount=2
render_job nats-url "$chart" --set global.config.NATS_URL=nats://nats.example.test:4222
render_job image "$chart" --set messagingBootstrap.image=example.test/runner:other
render_job runner-image "$chart" --set runnerGateway.image.tag=override
render_job replicas "$chart" --set messagingBootstrap.replicas=3
render_job max-bytes "$chart" --set messagingBootstrap.maxBytes.events=2147483648
render_job chart-version "$work/next-chart"

cmp -s "$work/default.name" "$work/unrelated.name" ||
  fail "the NATS bootstrap Job must keep its name while its spec is unchanged"
for variant in nats-url image runner-image replicas max-bytes chart-version; do
  if cmp -s "$work/default.name" "$work/$variant.name"; then
    fail "$variant: the NATS bootstrap Job must get a new name"
  fi
done

variants="default unrelated nats-url image runner-image replicas max-bytes chart-version"
for a in $variants; do
  for b in $variants; do
    if cmp -s "$work/$a.name" "$work/$b.name" && ! cmp -s "$work/$a.spec" "$work/$b.spec"; then
      fail "$a and $b render Job $(cat "$work/$a.name") with different specs; Helm would patch its immutable pod template"
    fi
  done
done

bootstrap='.spec.template.spec.containers[0]'
gateway='select(.kind == "Deployment" and .metadata.name == "platform-orchestrator-runner-gateway") | .spec.template.spec.containers[0].image'
test "$(yq "$bootstrap.image" "$work/default.yaml")" = "$(yq -N "$gateway" "$rendered")"
test "$(yq "$bootstrap.command[0]" "$work/default.yaml")" = /opt/runner/runner
test "$(yq "$bootstrap.args[0]" "$work/default.yaml")" = platform-nats-bootstrap
test "$(yq "$bootstrap.env[] | select(.name == \"NATS_TOKEN\").valueFrom.secretKeyRef.key" "$work/default.yaml")" = natsAuthToken

# The server binary requires no Alpine userland. Roll on config changes without
# a reloader sidecar or a permanent NATS administration pod.
server='select(.kind == "StatefulSet" and .metadata.name == "platform-orchestrator-nats") | .spec.template'
test "$(yq -N "$server | .spec.containers[].name" "$rendered")" = nats
yq -N "$server | .metadata.annotations.\"checksum/config\"" "$rendered" | grep -Eq '^[0-9a-f]{64}$'
test -z "$(yq -N 'select(.kind == "Deployment" and .metadata.labels."app.kubernetes.io/component" == "nats-box") | .metadata.name' "$rendered")"

# In production every NATS server needs its own node. The rule must match only
# servers: another Pod with the same label takes the node of a server, which
# then stays Pending.
yq '.platformOrchestratorValues' envs/production/state-values.yaml >"$work/production-values.yaml"
helm template platform-orchestrator "$chart" -f "$work/production-values.yaml" >"$work/production.yaml"
rule='select(.kind == "StatefulSet" and .metadata.name == "platform-orchestrator-nats")
  | .spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].labelSelector.matchExpressions[0]'
key=$(yq -N "$rule | .key" "$work/production.yaml")
value=$(yq -N "$rule | .values[0]" "$work/production.yaml")
[ "$(yq -N "$rule | .operator" "$work/production.yaml")" = In ] || fail "the NATS placement rule must use In"
workloads=$(KEY=$key VALUE=$value yq -N 'select(.spec.template.metadata.labels[strenv(KEY)] == strenv(VALUE)) | .metadata.name' "$work/production.yaml")
[ "$workloads" = platform-orchestrator-nats ] ||
  fail "the NATS placement rule ($key: $value) must match the servers only, not: $workloads"
