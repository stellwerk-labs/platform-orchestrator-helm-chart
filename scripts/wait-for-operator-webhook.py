"""Wait for real operator admission before the dependent Helmfile release."""

import os
import subprocess
import sys
import tempfile
import time

from kubectl_preferences import PROCESS_TIMEOUT, probe_preferences, run_kubectl


COLLECTOR = """\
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
"""
CLUSTER_ISSUER = """\
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  generateName: cert-manager-webhook-readiness-
spec:
  selfSigned: {}
"""
POSTGRES_CLUSTER = """\
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  generateName: cnpg-webhook-readiness-
spec:
  instances: 1
  storage:
    size: 1Gi
"""
PROBES = {
    "collector": {
        "manifest": COLLECTOR,
        "name": "OpenTelemetry Collector",
        "kind": "OpenTelemetryCollector",
        "api_version": "opentelemetry.io/v1beta1",
        "webhooks": ("mopentelemetrycollectorbeta.kb.io", "vopentelemetrycollectorcreateupdatebeta.kb.io"),
        "output": "jsonpath={.spec.upgradeStrategy}",
        # The mutating webhook supplies this default.
        "expected": "automatic",
    },
    "cluster-issuer": {
        "manifest": CLUSTER_ISSUER,
        "name": "cert-manager ClusterIssuer",
        "kind": "ClusterIssuer",
        "api_version": "cert-manager.io/v1",
        "webhooks": ("webhook.cert-manager.io",),
        "output": "jsonpath={.kind}",
        "expected": "ClusterIssuer",
    },
    "postgres-cluster": {
        "manifest": POSTGRES_CLUSTER,
        "name": "CloudNativePG Cluster",
        "kind": "Cluster",
        "api_version": "postgresql.cnpg.io/v1",
        "webhooks": ("mcluster.cnpg.io", "vcluster.cnpg.io"),
        "output": "jsonpath={.kind}",
        "expected": "Cluster",
    },
}
READINESS_TIMEOUT = 120
RETRY_INTERVAL = 3
OPERATOR_NAMESPACE = "opentelemetry-operator-system"


def retryable(error, probe):
    missing_resource = (
        error.startswith("error: resource mapping not found for ")
        and f'no matches for kind "{probe["kind"]}" in version "{probe["api_version"]}"' in error
    )
    webhook_error = (
        error.startswith("Error from server (InternalError): ")
        and any(f'failed calling webhook "{webhook}": failed to call webhook:' in error
                for webhook in probe["webhooks"])
    )
    transient = (
        "no endpoints available for service", "connect: connection refused",
        "x509: certificate signed by unknown authority", "context deadline exceeded",
        "request canceled while waiting for connection",
    )
    return missing_resource or (webhook_error and any(cause in error for cause in transient))


def wait_for_admission(command, namespace, deadline, probe):
    name = probe["name"]
    failure = f"No time left for a {name} admission request"
    while deadline - time.monotonic() >= PROCESS_TIMEOUT:
        status, output, failure = run_kubectl(command, PROCESS_TIMEOUT, probe["manifest"])
        if status == 0:
            if output == probe["expected"]:
                print(f"{name} admission is ready in {namespace}")
                return 0
            failure = f'{name} dry-run did not return the expected admission result {probe["expected"]}'
        elif (probe["kind"] == "OpenTelemetryCollector" and namespace == "opentelemetry"
              and failure.startswith("Error from server (NotFound):")
              and failure.endswith(f'namespaces "{namespace}" not found')):
            # Helm creates the Collector namespace after presync on a fresh install.
            namespace = OPERATOR_NAMESPACE
            command[2] = namespace
            continue
        elif not retryable(failure, probe):
            print(failure, file=sys.stderr)
            return 1

        if deadline - time.monotonic() < PROCESS_TIMEOUT + RETRY_INTERVAL:
            break
        time.sleep(RETRY_INTERVAL)

    print(f"Timed out waiting for {name} admission in {namespace}\n{failure}", file=sys.stderr)
    return 1


def main(namespace, context="", probe_name="collector"):
    if os.environ.get("STELLWERK_HELMFILE_SYNC") != "1":
        print("Run this deployment with scripts/helmfile-sync.sh so Helm and the admission probe share one kubeconfig.",
              file=sys.stderr)
        return 1

    probe = PROBES.get(probe_name)
    if probe is None:
        print(f"Unknown admission probe: {probe_name}", file=sys.stderr)
        return 2
    command = ["kubectl", "--namespace", namespace]
    kubeconfig = os.environ.get("STELLWERK_HELMFILE_KUBECONFIG")
    if kubeconfig:
        command.extend(("--kubeconfig", kubeconfig))
    if context:
        command.extend(("--context", context))
    deadline = time.monotonic() + READINESS_TIMEOUT
    try:
        with tempfile.TemporaryDirectory() as directory:
            command.extend(probe_preferences(directory))
            command.extend(("--request-timeout=12s", "create", "--dry-run=server",
                            "-o", probe["output"], "-f", "-"))
            return wait_for_admission(command, namespace, deadline, probe)
    except subprocess.TimeoutExpired:
        print(f'kubectl did not complete the {probe["name"]} admission probe within {PROCESS_TIMEOUT}s', file=sys.stderr)
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
