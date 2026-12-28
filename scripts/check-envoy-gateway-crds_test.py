import json
from pathlib import Path
import runpy
import unittest


ROOT = Path(__file__).resolve().parents[1]
CHECK = runpy.run_path(str(ROOT / "scripts/check-envoy-gateway-crds.py"))


def crd(name, version):
    return {"metadata": {"name": name}, "spec": {"versions": [version]}}


class EnvoyGatewayCRDCheck(unittest.TestCase):
    def test_fresh_cluster(self):
        for output in ("", '{"kind":"List","items":[]}'):
            self.assertEqual(list(CHECK["stale_crds"](output)), [])

    def test_route_requires_served_v1_storage(self):
        for name in ("tcproutes.gateway.networking.k8s.io", "udproutes.gateway.networking.k8s.io"):
            for served, storage in ((True, False), (False, True), (True, True)):
                with self.subTest(name=name, served=served, storage=storage):
                    resource = crd(name, {"name": "v1", "served": served, "storage": storage})
                    self.assertEqual(list(CHECK["stale_crds"](json.dumps({"items": [resource]}))),
                                     [] if served and storage else [name])

    def test_existing_envoy_crd_requires_the_new_schema(self):
        name = "envoyproxies.gateway.envoyproxy.io"
        old_fields = {"provider": {"type": "object"}}
        resource = crd(name, {"name": "v1alpha1", "served": True, "storage": True, "schema": {
            "openAPIV3Schema": {"properties": {"spec": {"properties": old_fields}}},
        }})
        self.assertEqual(list(CHECK["stale_crds"](json.dumps({"items": [resource]}))), [name])
        old_fields["lua"] = {"type": "object"}
        resource["metadata"]["annotations"] = {"meta.helm.sh/release-name": "provider-managed"}
        self.assertEqual(list(CHECK["stale_crds"](json.dumps({"items": [resource]}))), [])


if __name__ == "__main__":
    unittest.main()
