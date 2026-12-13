#!/usr/bin/env python3
"""Check the chart's API routes against the OpenAPI operations of the Core services.

The operations come from test/api-paths/<component>.txt, written by
scripts/sync-api-paths.py; test/api-paths/exposure.yaml names the operations
that stay inside the cluster.
"""
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts/platform-orchestrator"
_SPEC = importlib.util.spec_from_file_location("sync_api_paths", ROOT / "scripts/sync-api-paths.py")
SYNC = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(SYNC)
SNAPSHOTS = SYNC.SNAPSHOTS
COMPONENTS = SYNC.COMPONENTS


def as_json(*command, data=None):
    encoded = subprocess.check_output(["yq", "-o=json", "-I=0", *command], input=data, timeout=60).decode()
    return [json.loads(line) for line in encoded.splitlines() if line.strip() not in ("", "null")]


def route_rules():
    """(component, method or None, path match type, value, rewrite or None) of every rule that reaches a
    Core backend. A rewrite is (pattern, substitution) of the path, from a URLRewrite prefix replacement or
    from the regular expression of the Envoy Gateway HTTPRouteFilter the rule references."""
    raw = subprocess.check_output(["helm", "template", "platform-orchestrator", str(CHART),
                                   "--set-string", "global.gatewayApi.oidc.hostname=oidc.example.test"], timeout=60)
    documents = as_json(".", "-", data=raw)
    regexes = {item["metadata"]["name"]: item["spec"]["urlRewrite"]["path"]["replaceRegexMatch"]
               for item in documents if item["kind"] == "HTTPRouteFilter"}
    found = []
    for route in documents:
        if route["kind"] != "HTTPRoute":
            continue
        for rule in route["spec"]["rules"]:
            rewrite = None
            for item in rule.get("filters", []):
                if item["type"] == "URLRewrite":
                    match = rule["matches"][0]["path"]["value"]
                    rewrite = ("^" + re.escape(match), item["urlRewrite"]["path"]["replacePrefixMatch"])
                elif item["type"] == "ExtensionRef":
                    regex = regexes[item["extensionRef"]["name"]]
                    rewrite = (regex["pattern"], regex["substitution"])
            for backend in rule.get("backendRefs", []):
                component = backend["name"].removeprefix("platform-orchestrator-")
                if component in COMPONENTS:
                    found += [(component, match.get("method"), match["path"]["type"], match["path"]["value"], rewrite)
                              for match in rule["matches"]]
    return found


def reaches(rule, method, path):
    _, rule_method, kind, value, _ = rule
    if rule_method not in (None, method):
        return False
    if kind == "Exact":
        return path == value
    if kind == "PathPrefix":
        return path == value or path.startswith(value.rstrip("/") + "/")
    return re.fullmatch(value, path) is not None


def snapshot(component):
    """The (method, path) operations of a component."""
    lines = (SNAPSHOTS / f"{component}.txt").read_text(encoding="utf-8").splitlines()
    return {tuple(line.split(" ", 1)) for line in lines if line and not line.startswith("#")}


def pattern(expression):
    return re.compile(re.escape(expression).replace(r"\*\*", ".*").replace(r"\*", "[^/]+"))


def internal(patterns, path):
    """Whether the last exposure pattern that matches the path keeps it inside the cluster."""
    decision = False
    for expression in patterns:
        if pattern(expression.removeprefix("!")).fullmatch(path):
            decision = not expression.startswith("!")
    return decision


class RouteCoverageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rules = route_rules()
        cls.exposure = as_json(".", str(SNAPSHOTS / "exposure.yaml"))[0]
        cls.snapshots = {component: snapshot(component) for component in COMPONENTS}

    def owners(self, method, path):
        sample = re.sub(r"\{[^}]+\}", "x1", path)
        return {rule[0] for rule in self.rules if reaches(rule, method, sample)}

    def operations(self, component, internal_only):
        return sorted(operation for operation in self.snapshots[component]
                      if internal(self.exposure[component], operation[1]) == internal_only)

    def test_every_public_operation_reaches_only_its_own_service(self):
        wrong = [(component, method, path, sorted(self.owners(method, path)))
                 for component in COMPONENTS
                 for method, path in self.operations(component, internal_only=False)
                 if self.owners(method, path) != {component}]
        self.assertEqual(wrong, [], "public operations without exactly their own service as route owner")

    def test_every_route_rule_reaches_an_operation_of_its_service(self):
        # A rule that nothing in its service answers is stale. A browser
        # preflight rule (OPTIONS) stands for the operations of its path, and
        # a rewriting rule reaches the paths it rewrites to: an operation it
        # serves is the rewrite of a path the rule matches.
        def serves(rule, method, path):
            component, rule_method, kind, value, rewrite = rule
            sample = re.sub(r"\{[^}]+\}", "x1", path)
            if rewrite:
                pattern, substitution = rewrite
                prefix = re.sub(r"\\(.)", r"\1", pattern.removeprefix("^"))
                if not sample.startswith(substitution):
                    return False
                outside = prefix + sample.removeprefix(substitution)
                return (reaches((component, rule_method, kind, value, None), method, outside)
                        and re.sub(pattern, substitution, outside, count=1) == sample)
            return reaches((component, None if rule_method == "OPTIONS" else rule_method, kind, value, None),
                           method, sample)

        stale = [rule for rule in self.rules
                 if not any(serves(rule, method, path) for method, path in self.snapshots[rule[0]])]
        self.assertEqual(stale, [], "route rules that reach no operation of their service")

    def test_internal_operations_never_reach_their_service(self):
        exposed = []
        for component in COMPONENTS:
            for method, path in self.operations(component, internal_only=True):
                owners = self.owners(method, path)
                # Another service may serve the same path publicly (Core's
                # observation interface in front of the Data Plane's transport).
                public_elsewhere = all((method, path) in self.snapshots[owner]
                                       and not internal(self.exposure[owner], path) for owner in owners)
                if component in owners or not public_elsewhere:
                    exposed.append((component, method, path, sorted(owners)))
        self.assertEqual(exposed, [], "internal operations reachable through the gateway")

    def test_every_exposure_pattern_matches_an_operation(self):
        stale = [(component, expression) for component in COMPONENTS for expression in self.exposure[component]
                 if not any(pattern(expression.removeprefix("!")).fullmatch(path)
                            for _, path in self.snapshots[component])]
        self.assertEqual(stale, [], "exposure patterns that match no operation")

    def test_snapshots_come_from_the_pinned_images(self):
        # A snapshot names the tag it was taken from, which must be the pinned
        # one. Before a release it may name an unreleased commit instead; the
        # release preflight refuses that.
        for component, (repository, pin) in SYNC.pinned_images().items():
            source = SYNC.snapshot_source(component)
            with self.subTest(component=component):
                self.assertTrue(source and self.snapshots[component], f"{component}: needs one source and operations")
                name, tag = source
                self.assertEqual(name, repository)
                if tag:
                    self.assertEqual(tag, pin, f"{component}: refresh it with scripts/sync-api-paths.py")
                else:
                    print(f"{component}: snapshot of an unreleased commit", file=sys.stderr)

if __name__ == "__main__":
    unittest.main()
