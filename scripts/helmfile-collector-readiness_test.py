"""Exercise the local Collector gate with real Helmfile and kubectl clients."""

import json
import os
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
from threading import Thread
import unittest


ROOT = Path(__file__).resolve().parents[1]
SYNC = ROOT / "scripts/helmfile-sync.sh"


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
                   if not name.startswith(("HELM_KUBE", "HELMFILE", "STELLWERK_HELMFILE_SYNC"))}
            env["KUBECONFIG"] = ":first config:second config:"
            helmfile = ["-f", str(ROOT / "helmfile.yaml.gotmpl"), "--skip-deps", "--skip-refresh",
                        "-e", "local", "-l", "name=opentelemetry", "--kube-context", "fixture"]
            sync = ["sync", "--args=--dry-run=server --hide-secret"]

            def invoke(binary, *arguments, settings=env):
                return subprocess.run([binary, *arguments], cwd=temporary, env=settings,
                                      text=True, capture_output=True, timeout=30)

            result = invoke("helmfile", *helmfile, "--kubeconfig", "second config", *sync)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("scripts/helmfile-sync.sh", result.stderr)
            self.assertFalse(first.requests or second.requests)

            for config_args, expected, other in (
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


if __name__ == "__main__":
    unittest.main()
