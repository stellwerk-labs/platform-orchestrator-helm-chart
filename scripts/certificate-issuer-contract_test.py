#!/usr/bin/env python3
"""Check which issuer signs the gateway certificates, and the chart's own CA."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts/platform-orchestrator"
LEAVES = {"api-platform-orchestrator-cert", "console-platform-orchestrator-cert",
          "keycloak-platform-orchestrator-cert", "oidc-platform-orchestrator-cert"}
OIDC = {"global": {"gatewayApi": {"oidc": {
    "hostname": "oidc.example.test", "https": True,
    "tls": {"certificateRefs": [{"name": "oidc-platform-orchestrator-cert", "kind": "Secret"}]}}}}}


def render(certificates=None, values=None):
    """Render with an OIDC gateway, the given certificate settings and further values on top."""
    base = {"global": {**OIDC["global"], "certificates": certificates or {}}}
    with tempfile.TemporaryDirectory(prefix="certificate-issuer-contract-") as directory:
        command = ["helm", "template", "platform-orchestrator", str(CHART), "--namespace", "platform-orchestrator"]
        for index, layer in enumerate((base, values or {})):
            path = Path(directory) / f"values-{index}.json"
            path.write_text(json.dumps(layer), encoding="utf-8")
            command += ["-f", str(path)]
        raw = subprocess.check_output(command, timeout=60)
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", "-"], input=raw, timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def named(documents, kind):
    return {item["metadata"]["name"]: item for item in documents if item["kind"] == kind}


def core_trust(documents, component="data-plane"):
    """The trust setting and the mounted CA (Secret name, key, mount path) of a backend."""
    config = named(documents, "ConfigMap")[f"platform-orchestrator-{component}-config"]["data"]
    pod = named(documents, "Deployment")[f"platform-orchestrator-{component}"]["spec"]["template"]["spec"]
    volumes = {volume["name"]: volume for volume in pod.get("volumes", [])}
    mounts = {mount["name"]: mount for mount in pod["containers"][0].get("volumeMounts", [])}
    mounted = None
    if "core-ca" in volumes:
        secret = volumes["core-ca"]["secret"]
        mount = mounts["core-ca"]
        mounted = (secret["secretName"], secret["items"][0]["key"], mount["mountPath"], mount["subPath"],
                   mount["readOnly"])
    return config.get("SSL_CERT_DIR"), mounted


class ChartCATests(unittest.TestCase):
    def test_self_signed_installations_issue_every_gateway_certificate_from_one_kept_ca(self):
        documents = render()
        self.assertEqual(named(documents, "ClusterIssuer")["platform-orchestrator-issuer"]["spec"],
                         {"selfSigned": {}})
        certificates = named(documents, "Certificate")
        ca = certificates.pop("platform-orchestrator-ca")["spec"]
        self.assertEqual(ca, {
            "isCA": True,
            "commonName": "platform-orchestrator CA",
            "secretName": "platform-orchestrator-ca",
            "duration": "87600h",
            "privateKey": {"algorithm": "ECDSA", "size": 256, "rotationPolicy": "Never"},
            "issuerRef": {"kind": "ClusterIssuer", "name": "platform-orchestrator-issuer"},
        })
        issuers = named(documents, "Issuer")
        self.assertEqual(set(issuers), {"platform-orchestrator-ca"})
        self.assertEqual(issuers["platform-orchestrator-ca"]["spec"], {"ca": {"secretName": "platform-orchestrator-ca"}})
        self.assertEqual(set(certificates), LEAVES)
        for name, certificate in certificates.items():
            self.assertEqual(certificate["spec"]["issuerRef"],
                             {"kind": "Issuer", "name": "platform-orchestrator-ca"}, name)

    def test_ca_and_acme_issuers_sign_the_gateway_certificates_directly(self):
        for issuer in ({"type": "ca", "ca": {"secretName": "operator-ca"}},
                       {"type": "acme", "acme": {"email": "ops@example.com"}}):
            with self.subTest(issuer=issuer["type"]):
                documents = render({"issuer": issuer})
                self.assertIn(issuer["type"], named(documents, "ClusterIssuer")["platform-orchestrator-issuer"]["spec"])
                self.assertEqual(named(documents, "Issuer"), {})
                certificates = named(documents, "Certificate")
                self.assertEqual(set(certificates), LEAVES)
                for name, certificate in certificates.items():
                    self.assertEqual(certificate["spec"]["issuerRef"],
                                     {"kind": "ClusterIssuer", "name": "platform-orchestrator-issuer"}, name)

    def test_an_operator_issuer_gets_no_chart_issuer_or_ca(self):
        documents = render({"createIssuer": False, "issuerRef": {"name": "company-issuer", "kind": "ClusterIssuer"}})
        self.assertEqual(named(documents, "ClusterIssuer"), {})
        self.assertEqual(named(documents, "Issuer"), {})
        certificates = named(documents, "Certificate")
        self.assertEqual(set(certificates), LEAVES)
        for name, certificate in certificates.items():
            self.assertEqual(certificate["spec"]["issuerRef"],
                             {"kind": "ClusterIssuer", "name": "company-issuer"}, name)

    def test_without_chart_certificates_there_is_no_ca(self):
        documents = render({"enabled": False})
        self.assertEqual(named(documents, "Certificate"), {})
        self.assertEqual(named(documents, "Issuer"), {})


class DataPlaneTrustTests(unittest.TestCase):
    TRUSTED = ("/etc/stellwerk/core-ca",
               ("api-platform-orchestrator-cert", "ca.crt", "/etc/stellwerk/core-ca/ca.crt", "secret-value", True))

    def test_the_data_plane_trusts_the_ca_of_an_issuer_the_chart_creates(self):
        for certificates in ({}, {"issuer": {"type": "ca", "ca": {"secretName": "operator-ca"}}}):
            with self.subTest(certificates=certificates):
                documents = render(certificates)
                self.assertEqual(core_trust(documents), self.TRUSTED)
                for component in ("control-plane", "iam"):
                    self.assertEqual(core_trust(documents, component), (None, None), component)

    def test_the_mount_follows_a_renamed_api_certificate_secret(self):
        refs = {"global": {"gatewayApi": {"backend": {"tls": {"certificateRefs": [
            {"name": "api-tls-v2", "kind": "Secret"}]}}}}}
        self.assertEqual(core_trust(render(values=refs))[1][0], "api-tls-v2")

    def test_public_or_operator_issued_certificates_need_no_extra_trust(self):
        for certificates in ({"issuer": {"type": "acme", "acme": {"email": "ops@example.com"}}},
                             {"createIssuer": False, "issuerRef": {"name": "company-issuer", "kind": "ClusterIssuer"}},
                             {"enabled": False}):
            with self.subTest(certificates=certificates):
                self.assertEqual(core_trust(render(certificates)), (None, None))
        no_tls = {"global": {"gatewayApi": {"backend": {"https": False}}}}
        self.assertEqual(core_trust(render(values=no_tls)), (None, None))

    def test_an_operator_can_turn_the_trust_off_or_on(self):
        profile = lambda enabled: {"data-plane": {"configurationProfiles": {"coreTrust": {"enabled": enabled}}}}
        self.assertEqual(core_trust(render(values=profile(False))), (None, None))
        operator_ca = {"createIssuer": False, "issuerRef": {"name": "company-issuer", "kind": "ClusterIssuer"}}
        self.assertEqual(core_trust(render(operator_ca, values=profile(True))), self.TRUSTED)


if __name__ == "__main__":
    unittest.main()
