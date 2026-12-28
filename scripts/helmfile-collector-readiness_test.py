"""Exercise the admission gates with real Helmfile and kubectl 1.35+ clients."""

from contextlib import contextmanager, suppress
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import tempfile
from threading import Thread
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
SYNC = ROOT / "scripts/helmfile-sync.sh"
PROBE = ROOT / "scripts/wait-for-operator-webhook.py"


class ForbiddenAPI(BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.requests.append(self.path)
        self.send_response(403)
        self.end_headers()

    def log_message(self, *_):
        pass


@contextmanager
def fixture_api():
    with ThreadingHTTPServer(("127.0.0.1", 0), ForbiddenAPI) as server:
        server.requests = []
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            yield server
        finally:
            server.shutdown()
            worker.join()


def write_kubeconfig(path, server, credentials=None):
    path.write_text(json.dumps({
        "apiVersion": "v1",
        "kind": "Config",
        "clusters": [{"name": "fixture", "cluster": {"server": server}}],
        "contexts": [{"name": "fixture", "context": {"cluster": "fixture", "user": "fixture"}}],
        "current-context": "",
        "users": [{"name": "fixture", "user": credentials or {"token": "fixture"}}],
    }), encoding="utf-8")


class CollectorTargetContract(unittest.TestCase):
    def test_only_the_shared_kubeconfig_reaches_the_probe(self):
        with tempfile.TemporaryDirectory() as directory, fixture_api() as first, fixture_api() as second:
            temporary = Path(directory)
            for name, api in (("first config", first), ("second config", second)):
                write_kubeconfig(temporary / name, f"http://127.0.0.1:{api.server_port}")
            env = {name: value for name, value in os.environ.items()
                   if not name.startswith(("HELM_KUBE", "HELMFILE", "STELLWERK_HELMFILE"))}
            env["KUBECONFIG"] = ":first config:second config:"
            env["KUBERC"] = "off"
            helmfile = ["-f", str(ROOT / "helmfile.yaml.gotmpl"), "--skip-deps", "--skip-refresh",
                        "-e", "local", "-l", "name=opentelemetry", "--kube-context", "fixture"]
            sync = ["sync", "--args=--dry-run=server --hide-secret"]

            def invoke(binary, *arguments, settings=env):
                return subprocess.run([binary, *arguments], cwd=temporary, env=settings,
                                      text=True, capture_output=True, timeout=30)

            for environment in ("local", "production"):
                for release in ("opentelemetry", "cluster-issuer"):
                    with self.subTest(environment=environment, release=release):
                        overrides = {"local": environment, "name=opentelemetry": f"name={release}"}
                        environment_args = [overrides.get(value, value) for value in helmfile]
                        result = invoke("helmfile", *environment_args, "--kubeconfig", str(temporary / "second config"), *sync)
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("scripts/helmfile-sync.sh", result.stderr)
                        self.assertFalse(first.requests or second.requests)

            for config_args, expected, other in (
                (["--kubeconfig", "second config"], second, first),
                (["--kubeconfig", "first config", "--kubeconfig=second config"], second, first),
                (["--kubeconfig=second config", "--kubeconfig="], first, second),
            ):
                first.requests.clear()
                second.requests.clear()
                result = invoke(SYNC, *helmfile, *config_args, *sync)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("failed to download openapi", result.stderr)
                self.assertTrue(expected.requests)
                self.assertFalse(other.requests)

            first.requests.clear()
            second.requests.clear()
            result = invoke("helmfile", *helmfile, "template")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("kind: OpenTelemetryCollector", result.stdout)
            self.assertFalse(first.requests or second.requests)

            issuer_args = ["name=cluster-issuer" if value == "name=opentelemetry" else value for value in helmfile]
            result = invoke(SYNC, *issuer_args, "--kubeconfig", "second config", *sync)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("failed to download openapi", result.stderr)
            self.assertTrue(second.requests)
            self.assertFalse(first.requests)
            second.requests.clear()
            result = invoke("helmfile", *issuer_args, "template")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("kind: ClusterIssuer", result.stdout)
            self.assertFalse(first.requests or second.requests)

            for options, settings in (
                (["--kubeconfig"], env),
                *(([option, "--dry-run=server --kube-apiserver=http://127.0.0.1:1"], env)
                  for option in ("--args", "--sync-args", "--diff-args", "--template-args")),
                (["--args=--kubeconfig=other"], env),
                ([], dict(env, HELM_KUBECONTEXT="other")),
            ):
                result = invoke(SYNC, *options, settings=settings)
                self.assertEqual(result.returncode, 2, result.stderr)
            self.assertFalse(first.requests or second.requests)

            fallback_env = dict(env, KUBECONFIG="also missing", KUBERNETES_MASTER=f"http://127.0.0.1:{second.server_port}")
            for path in ("missing", str(temporary)):
                result = invoke(SYNC, *helmfile, f"--kubeconfig={path}", *sync, settings=fallback_env)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("Cannot read the requested kubeconfig file", result.stderr)
            missing = dict(fallback_env, STELLWERK_HELMFILE_SYNC="1", STELLWERK_HELMFILE_KUBECONFIG="missing")
            result = invoke(sys.executable, PROBE, "fixture", settings=missing)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("stat missing: no such file", result.stderr)
            self.assertFalse(first.requests or second.requests)

    def test_kuberc_cannot_retarget_probe_or_allow_blocked_credentials(self):
        with tempfile.TemporaryDirectory() as directory, fixture_api() as first, fixture_api() as second:
            temporary = Path(directory)
            config = temporary / "kubeconfig"
            kuberc = temporary / "kuberc"
            write_kubeconfig(config, f"http://127.0.0.1:{first.server_port}")
            preferences = {
                "apiVersion": "kubectl.config.k8s.io/v1beta1", "kind": "Preference",
                "defaults": [{"command": "create", "options": [
                    {"name": "server", "default": f"http://127.0.0.1:{second.server_port}"},
                ]}],
            }
            env = dict(os.environ, KUBECONFIG=str(config), KUBERC=str(kuberc),
                       KUBECTL_KUBERC="true", STELLWERK_HELMFILE_SYNC="1", STELLWERK_HELMFILE_KUBECONFIG="")

            def probe():
                kuberc.write_text(json.dumps(preferences), encoding="utf-8")
                return subprocess.run([sys.executable, PROBE, "fixture", "fixture"], env=env,
                                      text=True, capture_output=True, timeout=20)

            result = probe()
            self.assertIn("failed to download openapi", result.stderr)
            self.assertTrue(first.requests)
            self.assertFalse(second.requests)
            first.requests.clear()

            marker = temporary / "credential-ran"
            write_kubeconfig(config, f"https://127.0.0.1:{first.server_port}", {"exec": {
                "command": sys.executable,
                "args": ["-c", "import pathlib, sys; pathlib.Path(sys.argv[1]).touch()", str(marker)],
                "apiVersion": "client.authentication.k8s.io/v1", "interactiveMode": "Never",
            }})
            # The name field is accepted by kubectl 1.35 and later clients.
            for policy in ({"credentialPluginPolicy": "DenyAll"},
                           {"credentialPluginPolicy": "Allowlist",
                            "credentialPluginAllowlist": [{"name": "/fixture/a-different-plugin"}]}):
                preferences.update(policy)
                result = probe()
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertRegex(result.stderr, r'getting credentials: plugin .*not (allowed|permitted)')
                self.assertFalse(marker.exists())
                self.assertFalse(first.requests or second.requests)

            preferences["credentialPluginAllowlist"] = [{"name": sys.executable}]
            probe()
            self.assertTrue(marker.exists())
            self.assertFalse(second.requests)


class CollectorProcessContract(unittest.TestCase):
    def test_deadline_and_signals_stop_the_kubectl_process_group(self):
        with tempfile.TemporaryDirectory() as directory, fixture_api() as server:
            temporary = Path(directory)
            started = temporary / "pids"
            config = temporary / "config"
            helper = temporary / "credential.py"
            helper.write_text("""\
import json, os, pathlib, subprocess, sys, time
child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(120)'])
receipt = pathlib.Path(sys.argv[1])
receipt.with_suffix('.tmp').write_text(json.dumps([os.getpgrp(), os.getpid(), child.pid]))
receipt.with_suffix('.tmp').replace(receipt)
time.sleep(120)
""", encoding="utf-8")
            write_kubeconfig(config, f"https://127.0.0.1:{server.server_port}", {"exec": {
                "command": sys.executable, "args": [str(helper), str(started)],
                "apiVersion": "client.authentication.k8s.io/v1", "interactiveMode": "Never",
            }})
            env = dict(os.environ, KUBECONFIG=str(config), KUBERC="off", STELLWERK_HELMFILE_SYNC="1",
                       STELLWERK_HELMFILE_KUBECONFIG="")

            for signum in (None, signal.SIGTERM, signal.SIGINT):
                with self.subTest(signal=signum):
                    with suppress(FileNotFoundError):
                        started.unlink()
                    begin = time.monotonic()
                    with subprocess.Popen([sys.executable, PROBE, "fixture", "fixture"], env=env,
                                          text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as runner:
                        group = None
                        try:
                            while not started.exists() and time.monotonic() - begin < 5:
                                time.sleep(0.025)
                            group, parent, child = json.loads(started.read_text(encoding="utf-8"))
                            if signum is not None:
                                # The credential process may still hold stderr after kubectl exits.
                                os.kill(group, signal.SIGKILL)
                                runner.send_signal(signum)
                            _, stderr = runner.communicate(timeout=18 if signum is None else 3)
                            if signum is None:
                                self.assertEqual(runner.returncode, 1, stderr)
                                self.assertIn("did not complete the OpenTelemetry Collector admission probe within 15s", stderr)
                                self.assertLess(time.monotonic() - begin, 18)
                            else:
                                self.assertEqual(runner.returncode, 128 + signum, stderr)

                            # A killed orphan can briefly remain as a zombie until it is reaped.
                            states = subprocess.run(["ps", "-o", "stat=", "-p", f"{parent},{child}"],
                                                    text=True, capture_output=True, timeout=3).stdout.split()
                            self.assertTrue(all(state.startswith("Z") for state in states), states)
                        finally:
                            if group is not None:
                                with suppress(ProcessLookupError):
                                    os.killpg(group, signal.SIGKILL)
                            if runner.poll() is None:
                                runner.kill()


class CertManagerAdmissionContract(unittest.TestCase):
    def test_only_cert_manager_transport_errors_are_retried(self):
        helper = runpy.run_path(str(PROBE))
        retryable = helper["retryable"]
        probe = helper["PROBES"]["cluster-issuer"]
        error = ('Error from server (InternalError): failed calling webhook "webhook.cert-manager.io": '
                 'failed to call webhook: net/http: request canceled while waiting for connection')
        self.assertTrue(retryable(error, probe))
        self.assertFalse(retryable(error.replace("webhook.cert-manager.io", "unrelated.example"), probe))
        self.assertFalse(retryable('Error from server (Forbidden): admission webhook "webhook.cert-manager.io" '
                                   'denied the request: context deadline exceeded policy threshold', probe))


if __name__ == "__main__":
    unittest.main()
