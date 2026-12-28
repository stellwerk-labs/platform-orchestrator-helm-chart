"""Keep kubectl credential restrictions without applying command aliases or defaults."""

from contextlib import suppress
import json
import os
from pathlib import Path
import signal
import subprocess
import sys


PROCESS_TIMEOUT = 15


def kill_group(group):
    with suppress(ProcessLookupError):
        os.killpg(group, signal.SIGKILL)


def run_kubectl(command, timeout, manifest=""):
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
                output, errors = process.communicate(manifest, timeout=timeout)
            except subprocess.TimeoutExpired:
                # The group may still contain an exec credential helper after kubectl exits.
                kill_group(process.pid)
                raise
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)
        if cancelled is not None:
            raise SystemExit(128 + cancelled)
    return process.returncode, output.strip(), errors.strip()


def probe_preferences(directory):
    configured = os.environ.get("KUBERC")
    if configured == "off" or os.environ.get("KUBECTL_KUBERC", "").lower() == "false":
        return []

    source = Path(configured) if configured else Path.home() / ".kube/kuberc"
    if not configured:
        try:
            source.stat()
        except FileNotFoundError:
            # There is no active policy to copy. Keep a newly created file from changing this probe.
            os.environ["KUBERC"] = "off"
            return []
    reader = ["kuberc", "view", "--kuberc", str(source), "--output=json"]
    status, output, failure = run_kubectl(["kubectl", *reader], PROCESS_TIMEOUT)
    if status and failure == 'error: unknown command "kuberc" for "kubectl"':
        # kubectl 1.35 exposes the native preferences reader under alpha.
        status, output, failure = run_kubectl(["kubectl", "alpha", *reader], PROCESS_TIMEOUT)
    if status:
        raise ValueError(f"Cannot read kubectl preferences: {failure}")

    # Keep credential plugin restrictions while excluding command defaults and aliases.
    preferences = json.loads(output)
    preferences.pop("defaults", None)
    preferences.pop("aliases", None)
    snapshot = Path(directory) / "kuberc"
    snapshot.write_text(json.dumps(preferences), encoding="utf-8")
    return ["--kuberc", str(snapshot)]


if __name__ == "__main__":
    try:
        options = probe_preferences(sys.argv[1])
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit(f"Cannot load kubectl preferences: {error}")
    print(options[-1] if options else "off")
