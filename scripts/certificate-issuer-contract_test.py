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


def render(certificates=None):
    values = {"global": {**OIDC["global"], "certificates": certificates or {}}}
    with tempfile.TemporaryDirectory(prefix="certificate-issuer-contract-") as directory:
        path = Path(directory) / "values.json"
        path.write_text(json.dumps(values), encoding="utf-8")
        raw = subprocess.check_output(["helm", "template", "platform-orchestrator", str(CHART),
                                       "--namespace", "platform-orchestrator", "-f", str(path)], timeout=60)
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", ".", "-"], input=raw, timeout=30).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def named(documents, kind):
    return {item["metadata"]["name"]: item for item in documents if item["kind"] == kind}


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


if __name__ == "__main__":
    unittest.main()
