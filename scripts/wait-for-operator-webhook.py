"""Wait for real OpenTelemetry Collector admission before the Helmfile sync."""

from contextlib import suppress
import os
import signal
import subprocess
import sys
import time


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
PROCESS_TIMEOUT = 15
READINESS_TIMEOUT = 120
RETRY_INTERVAL = 3


def kill_group(group):
    with suppress(ProcessLookupError):
        os.killpg(group, signal.SIGKILL)


def create_collector(command, timeout):
    process = None
    cancelled = None

    def cancel(signum, _):
        nonlocal cancelled
        cancelled = signum
        if process is not None:
            kill_group(process.pid)

    handlers = {sig: signal.signal(sig, cancel) for sig in (signal.SIGTERM, signal.SIGINT)}
    try:
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True, start_new_session=True) as process:
            if cancelled is not None:
                kill_group(process.pid)
            try:
                strategy, errors = process.communicate(PROBE, timeout=timeout)
            except subprocess.TimeoutExpired:
                # The group may still contain an exec credential helper after kubectl exits.
                kill_group(process.pid)
                raise
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)
        if cancelled is not None:
            raise SystemExit(128 + cancelled)
    return process.returncode, strategy.strip(), errors.strip()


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


def main(namespace, context=""):
    if os.environ.get("STELLWERK_HELMFILE_SYNC") != "1":
        print("Run this deployment with scripts/helmfile-sync.sh so Helm and the Collector probe share one kubeconfig.",
              file=sys.stderr)
        return 1

    command = ["kubectl", "--namespace", namespace]
    if context:
        command.extend(("--context", context))
    command.extend(("--request-timeout=12s", "create", "--dry-run=server",
                    "-o", "jsonpath={.spec.upgradeStrategy}", "-f", "-"))

    deadline = time.monotonic() + READINESS_TIMEOUT
    failure = "No time left for a Collector admission request"
    while deadline - time.monotonic() >= PROCESS_TIMEOUT:
        try:
            status, strategy, failure = create_collector(command, PROCESS_TIMEOUT)
        except subprocess.TimeoutExpired:
            print(f"kubectl did not complete the Collector admission probe within {PROCESS_TIMEOUT}s", file=sys.stderr)
            return 1
        except OSError as error:
            print(error, file=sys.stderr)
            return 1
        if status == 0:
            # Operator v0.144.0 sets this default through its mutating webhook.
            if strategy == "automatic":
                print(f"OpenTelemetry Collector admission is ready in {namespace}")
                return 0
            failure = "Collector dry-run did not receive the webhook default spec.upgradeStrategy=automatic"
        elif not retryable(failure):
            print(failure, file=sys.stderr)
            return 1

        if deadline - time.monotonic() < PROCESS_TIMEOUT + RETRY_INTERVAL:
            break
        time.sleep(RETRY_INTERVAL)

    print(f"Timed out waiting for OpenTelemetry Collector admission in {namespace}\n{failure}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
