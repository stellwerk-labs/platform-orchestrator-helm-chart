"""Check existing CRDs before reconciling with Envoy Gateway 1.10."""

import json
import os
import subprocess
import sys
import tempfile

from kubectl_preferences import PROCESS_TIMEOUT, probe_preferences, run_kubectl


ROUTES = ("tcproutes.gateway.networking.k8s.io", "udproutes.gateway.networking.k8s.io")
# The changed Envoy extension CRDs keep the same API version. Check for a
# field added by 1.10 in each schema, regardless of CRD owner or apply method.
EXTENSIONS = {
    "backends.gateway.envoyproxy.io": ("kubernetesService",),
    "backendtrafficpolicies.gateway.envoyproxy.io": ("http1",),
    "clienttrafficpolicies.gateway.envoyproxy.io": ("headers", "disableRetryAfterHeader"),
    "envoyextensionpolicies.gateway.envoyproxy.io": ("backends",),
    "envoyproxies.gateway.envoyproxy.io": ("lua",),
    "httproutefilters.gateway.envoyproxy.io": ("requestMirror",),
    "securitypolicies.gateway.envoyproxy.io": ("oidc", "codeVerifierTTL"),
}


def stale_crds(output):
    # kubectl 1.35 can produce no JSON at all when none of the names exist.
    items = json.loads(output)["items"] if output else []
    for crd in items:
        name = crd["metadata"]["name"]
        expected = "v1" if name in ROUTES else "v1alpha1"
        version = next((v for v in crd["spec"]["versions"] if v["name"] == expected
                        and v["served"] and v["storage"]), None)
        if version is None:
            yield name
        elif name in EXTENSIONS:
            schema = version["schema"]["openAPIV3Schema"]
            for key in ("spec", *EXTENSIONS[name]):
                schema = schema.get("properties", {}).get(key, {})
            if not schema:
                yield name


def main(context=""):
    if os.environ.get("STELLWERK_HELMFILE_SYNC") != "1":
        sys.exit("Run scripts/helmfile-sync.sh so Helm and the Envoy CRD check share one kubeconfig.")

    command = ["kubectl"]
    kubeconfig = os.environ.get("STELLWERK_HELMFILE_KUBECONFIG")
    if kubeconfig:
        command.extend(("--kubeconfig", kubeconfig))
    if context:
        command.extend(("--context", context))
    try:
        with tempfile.TemporaryDirectory() as directory:
            command.extend(probe_preferences(directory))
            command.extend(("--request-timeout=12s", "get", "crd", *ROUTES, *EXTENSIONS,
                            "--ignore-not-found", "--output=json"))
            status, output, _ = run_kubectl(command, PROCESS_TIMEOUT)
        if status:
            sys.exit("Cannot inspect existing Gateway API and Envoy CRDs.")
        stale = sorted(stale_crds(output))
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired):
        sys.exit("Cannot inspect existing Gateway API and Envoy CRDs.")

    if stale:
        sys.exit("Update these CRDs before upgrading Envoy Gateway 1.10.1: " + ", ".join(stale)
                 + ". See the Envoy Gateway upgrade instructions in docs/releases/v0.14.0.md.")


if __name__ == "__main__":
    main(*sys.argv[1:])
