"""Exercise the chart's online Vault mount upgrade guard with a read-only API fixture."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import tempfile
from threading import Thread
import unittest
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts/platform-orchestrator"
GROUPS = {
    "apps/v1": ("Deployment", "StatefulSet"),
    "batch/v1": ("Job",),
    "cert-manager.io/v1": ("Certificate", "ClusterIssuer"),
    "networking.k8s.io/v1": ("NetworkPolicy",),
    "rbac.authorization.k8s.io/v1": ("Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding"),
}
CORE = ("ConfigMap", "Secret", "Service", "ServiceAccount")


class ReadOnlyAPI(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        components = path.split("/")
        if path == "/version":
            value = {"major": "1", "minor": "35", "gitVersion": "v1.35.0"}
        elif path == "/api":
            value = {"kind": "APIVersions", "apiVersion": "v1", "versions": ["v1"]}
        elif path == "/apis":
            groups = []
            for version in GROUPS:
                group = version.split("/")[0]
                entry = {"groupVersion": version, "version": "v1"}
                groups.append({"name": group, "versions": [entry], "preferredVersion": entry})
            value = {"kind": "APIGroupList", "apiVersion": "v1", "groups": groups}
        elif path == "/api/v1" or path.removeprefix("/apis/") in GROUPS:
            version = "v1" if path == "/api/v1" else path.removeprefix("/apis/")
            value = {"kind": "APIResourceList", "apiVersion": "v1", "groupVersion": version,
                     "resources": [{"name": kind.lower() + "s", "kind": kind,
                                    "namespaced": not kind.startswith("Cluster")}
                                   for kind in GROUPS.get(version, CORE)]}
        elif path.endswith("/secrets"):
            value = {"kind": "SecretList", "apiVersion": "v1", "items": []}
        elif components[-2] in ("configmaps", "deployments"):
            name = components[-1]
            services = ("contract-control-plane", "contract-data-plane")
            metadata = {"name": name, "labels": {"app.kubernetes.io/managed-by": "Helm"},
                        "annotations": {"meta.helm.sh/release-name": "contract",
                                        "meta.helm.sh/release-namespace": "fixture"}}
            if name in tuple(service + "-config" for service in services):
                value = {"apiVersion": "v1", "kind": "ConfigMap", "metadata": metadata, "data": {}}
            elif name in services:
                value = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": metadata, "spec": {
                    "template": {"spec": {"containers": [{"name": name.removeprefix("contract-"),
                        "envFrom": [{"configMapRef": {"name": name + "-config"}}]}]}}}}
            else:
                self.send_error(404)
                return
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(value).encode())


class VaultMountUpgrade(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        api = ThreadingHTTPServer(("127.0.0.1", 0), ReadOnlyAPI)
        worker = Thread(target=api.serve_forever)
        worker.start()
        cls.addClassCleanup(api.server_close)
        cls.addClassCleanup(worker.join)
        cls.addClassCleanup(api.shutdown)
        cls.config = Path(temporary.name) / "kubeconfig"
        cls.config.write_text(json.dumps({
            "apiVersion": "v1", "kind": "Config", "current-context": "fixture",
            "clusters": [{"name": "fixture", "cluster": {"server": f"http://127.0.0.1:{api.server_port}"}}],
            "contexts": [{"name": "fixture", "context": {"cluster": "fixture"}}],
        }), encoding="utf-8")

    def render(self, *values, upgrade=True, offline=False):
        mode = "client" if offline else "server"
        args = ["helm", "template", "contract", str(CHART), "--namespace", "fixture",
                f"--dry-run={mode}", "--disable-openapi-validation", "--kubeconfig", str(self.config)]
        if upgrade:
            args.append("--is-upgrade")
        for value in ("global.gatewayApi.enabled=false", "global.certificates.enabled=false", "keycloak.enabled=false",
                      "cnpg-databases.enabled=false", "nats.enabled=false", *values):
            args.extend(("--set-string" if "VAULT_" in value else "--set", value))
        # Never retain or print generated Helm Secrets.
        return subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=30)

    def test_allowed_without_a_live_change(self):
        target = "global.config.VAULT_KV_MOUNT=external/team"
        for result in (self.render(), self.render(target, upgrade=False), self.render(target, offline=True)):
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_vault_kv_change_requires_the_exact_acknowledgement(self):
        target = "global.config.VAULT_KV_MOUNT=external/team"
        acknowledgement = "global.vaultMigration.acknowledgedMountChanges.VAULT_KV_MOUNT"
        for values in ((target,), (target, acknowledgement + ".from=other", acknowledgement + ".to=external/team")):
            result = self.render(*values)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("changes VAULT_KV_MOUNT", result.stderr)
        result = self.render(target, acknowledgement + ".from=secret", acknowledgement + ".to=external/team")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_data_plane_transit_and_literal_environment_overrides(self):
        for override in ("data-plane.config.VAULT_TRANSIT_MOUNT=elsewhere/transit",
                         "global.config.VAULT_TRANSIT_MOUNT=elsewhere/transit"):
            result = self.render(override)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("data-plane changes VAULT_TRANSIT_MOUNT", result.stderr)
        result = self.render("control-plane.env[0].name=VAULT_KV_MOUNT", "control-plane.env[0].value=elsewhere/secret")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("control-plane changes VAULT_KV_MOUNT", result.stderr)

    def test_external_environment_sources_remain_supported(self):
        result = self.render("control-plane.env[0].name=VAULT_KV_MOUNT",
                             "control-plane.env[0].valueFrom.configMapKeyRef.name=external-settings",
                             "control-plane.env[0].valueFrom.configMapKeyRef.key=latest-kv")
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
