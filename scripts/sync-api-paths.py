#!/usr/bin/env python3
"""Refresh test/api-paths/<component>.txt from the OpenAPI specs of the Core services.

Each snapshot lists every operation ("METHOD /path") in the openapi/ directory of
a service at a Git ref, with enum path parameters expanded, under a header that
names its source. scripts/api-route-coverage_test.py checks the chart's routes
against them.

At a release, after pinning the images, refresh all three from the pinned tags:

  scripts/sync-api-paths.py --source control-plane=../platform-orchestrator-cp \\
    --source data-plane=../platform-orchestrator-dp --source iam=../platform-orchestrator-iam

A source is a local clone; it defaults to the tag pinned in values.yaml, and
PATH@REF names another ref. Several sources of one component are merged, for a
release that still has to merge branches. Only `git show` and `git ls-tree` are
used: nothing is fetched.
"""
import argparse
import itertools
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
VALUES = ROOT / "charts/platform-orchestrator/values.yaml"
SNAPSHOTS = ROOT / "test/api-paths"
COMPONENTS = ("control-plane", "data-plane", "iam")
METHODS = ("get", "put", "post", "patch", "delete", "options", "head")
SOURCE = re.compile(r"^# source: (?P<name>\S+)(?: tag=(?P<tag>\S+))? commit=(?P<commit>[0-9a-f]{40})$", re.M)


def pinned_images():
    """{component: (image repository name, tag)} from the chart's image pins."""
    values = json.loads(subprocess.check_output(["yq", "-o=json", ".", str(VALUES)], timeout=30))
    return {component: (values[component]["image"]["repository"].rsplit("/", 1)[-1],
                        values[component]["image"]["tag"].split("@", 1)[0])
            for component in COMPONENTS}


def snapshot_sources(component):
    """The (repository name, tag or None) of each source a snapshot names."""
    text = (SNAPSHOTS / f"{component}.txt").read_text(encoding="utf-8")
    return [(match["name"], match["tag"]) for match in SOURCE.finditer(text)]


def unpinned(pins, sources):
    """The components whose snapshot sources are not all exactly the pinned image's tag."""
    return [component for component, pin in pins.items()
            if not sources.get(component) or any(source != pin for source in sources[component])]


def git(repository, *arguments):
    return subprocess.check_output(["git", "-C", str(repository), *arguments], timeout=60)


def load(text):
    if text.lstrip().startswith(b"{"):
        return json.loads(text)
    return json.loads(subprocess.check_output(["yq", "-o=json", ".", "-"], input=text, timeout=60))


def operations(document):
    """Every "METHOD /path" of one OpenAPI document, enum path parameters expanded."""
    shared = (document.get("components") or {}).get("parameters") or {}

    def resolve(parameter):
        reference = parameter.get("$ref")
        if reference is None:
            return parameter
        if not reference.startswith("#/components/parameters/"):
            raise ValueError(f"unsupported parameter reference {reference}")
        return shared[reference.rsplit("/", 1)[-1]]

    found = set()
    for path, item in (document.get("paths") or {}).items():
        for method in METHODS:
            if method not in item:
                continue
            parameters = {}
            for parameter in map(resolve, (item.get("parameters") or []) + (item[method].get("parameters") or [])):
                parameters[(parameter["name"], parameter["in"])] = parameter
            enums = {name: (parameter.get("schema") or {}).get("enum") or parameter.get("enum")
                     for (name, location), parameter in parameters.items() if location == "path"}
            expanded = [name for name in re.findall(r"\{([^}]+)\}", path) if enums.get(name)]
            for values in itertools.product(*(enums[name] for name in expanded)):
                concrete = path
                for name, value in zip(expanded, values):
                    concrete = concrete.replace("{" + name + "}", str(value))
                found.add(f"{method.upper()} {concrete}")
    return found


def snapshot(source, default_ref):
    """(header line, operations) of one source, PATH or PATH@REF."""
    path, _, ref = source.partition("@")
    ref = ref or default_ref
    commit = git(path, "rev-parse", "--verify", f"{ref}^{{commit}}").decode().strip()
    remote = git(path, "config", "--get", "remote.origin.url").decode().strip()
    name = re.sub(r"\.git$", "", remote.rstrip("/").rsplit("/", 1)[-1])
    tagged = subprocess.run(["git", "-C", path, "rev-parse", "--verify", "--quiet", f"refs/tags/{ref}"],
                            capture_output=True, timeout=60).returncode == 0
    found = set()
    for file in git(path, "ls-tree", "--name-only", commit, "openapi/").decode().split():
        if file.endswith((".json", ".yaml", ".yml")):
            found |= operations(load(git(path, "show", f"{commit}:{file}")))
    tag = f" tag={ref}" if tagged else ""
    return f"# source: {name}{tag} commit={commit}", found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", action="append", required=True, metavar="COMPONENT=PATH[@REF]",
                        help="a local clone of a component's service; repeat per component")
    arguments = parser.parse_args()
    images = pinned_images()
    sources = {}
    for entry in arguments.source:
        component, _, source = entry.partition("=")
        if component not in COMPONENTS or not source:
            parser.error(f"--source must be COMPONENT=PATH[@REF] with COMPONENT one of {', '.join(COMPONENTS)}")
        sources.setdefault(component, []).append(source)
    for component, entries in sources.items():
        headers, found = [], set()
        for source in entries:
            header, operations_of_source = snapshot(source, images[component][1])
            headers.append(header)
            found |= operations_of_source
        lines = [f"# Operations in the OpenAPI specs of the {component} service, written by",
                 "# scripts/sync-api-paths.py. Refresh them whenever its image pin changes.",
                 *headers, *sorted(found, key=lambda line: (line.split(" ", 1)[1], line))]
        (SNAPSHOTS / f"{component}.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
        print(f"{component}: {len(found)} operations from {len(entries)} source(s)")


if __name__ == "__main__":
    main()
