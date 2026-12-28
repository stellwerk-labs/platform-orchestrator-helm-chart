"""Wait for real OpenTelemetry Collector admission before the Helmfile sync."""

import os
import subprocess
import sys
import tempfile
import time

from kubectl_preferences import PROCESS_TIMEOUT, probe_preferences, run_kubectl


PROBE = """\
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
READINESS_TIMEOUT = 120
RETRY_INTERVAL = 3
OPERATOR_NAMESPACE = "opentelemetry-operator-system"


def retryable(error):
    missing_collector = (
        error.startswith("error: resource mapping not found for ")
        and 'no matches for kind "OpenTelemetryCollector" in version "opentelemetry.io/v1beta1"' in error
    )
    collector_webhook_error = (
        error.startswith("Error from server (InternalError): ")
        and any(f'failed calling webhook "{webhook}": failed to call webhook:' in error for webhook in (
            "mopentelemetrycollectorbeta.kb.io", "vopentelemetrycollectorcreateupdatebeta.kb.io",
        ))
    )
    transient = (
        "no endpoints available for service", "connect: connection refused",
        "x509: certificate signed by unknown authority", "context deadline exceeded",
    )
    return missing_collector or (collector_webhook_error and any(cause in error for cause in transient))


def wait_for_collector(command, namespace, deadline):
    failure = "No time left for a Collector admission request"
    while deadline - time.monotonic() >= PROCESS_TIMEOUT:
        status, strategy, failure = run_kubectl(command, PROCESS_TIMEOUT, PROBE)
        if status == 0:
            # The Operator sets this default through its mutating webhook.
            if strategy == "automatic":
                print(f"OpenTelemetry Collector admission is ready in {namespace}")
                return 0
            failure = "Collector dry-run did not receive the webhook default spec.upgradeStrategy=automatic"
        elif (namespace == "opentelemetry" and failure.startswith("Error from server (NotFound):")
              and failure.endswith(f'namespaces "{namespace}" not found')):
            # Helm creates the Collector namespace after presync on a fresh install.
            namespace = OPERATOR_NAMESPACE
            command[2] = namespace
            continue
        elif not retryable(failure):
            print(failure, file=sys.stderr)
            return 1

        if deadline - time.monotonic() < PROCESS_TIMEOUT + RETRY_INTERVAL:
            break
        time.sleep(RETRY_INTERVAL)

    print(f"Timed out waiting for OpenTelemetry Collector admission in {namespace}\n{failure}", file=sys.stderr)
    return 1


def main(namespace, context=""):
    if os.environ.get("STELLWERK_HELMFILE_SYNC") != "1":
        print("Run this deployment with scripts/helmfile-sync.sh so Helm and the Collector probe share one kubeconfig.",
              file=sys.stderr)
        return 1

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
                            "-o", "jsonpath={.spec.upgradeStrategy}", "-f", "-"))
            return wait_for_collector(command, namespace, deadline)
    except subprocess.TimeoutExpired:
        print(f"kubectl did not complete the Collector admission probe within {PROCESS_TIMEOUT}s", file=sys.stderr)
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
