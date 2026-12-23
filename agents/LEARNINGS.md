# Learnings


## 2026-11-12: qualification boundaries

- A paginated first page cannot prove version absence. Complete catalogue summaries require version-read permission, not just catalogue read access.
- `require` prevents plaintext fallback but does not generally authenticate server identity. CA verification uses existing driver settings; a private-key mount needs its own restrictive permissions.

## 2026-11-13: Infracost configuration closure

- The customer Infracost key belongs to the Admin/DP encrypted installation policy. Helm supplies no feed URL or plaintext API key; runtime dispatch follows the existing deployment-token trust boundary.


## 2026-11-13: Chart release preparation

The generated parent README comes from README.md.gotmpl, including release guidance; edit the template and run make docs. Nested component versions and appVersion do not substitute for final digest qualification.


## 2026-11-14: Qualified pin and contract preparation

Image pin updates can invalidate deliberate test expectations. Search the existing contracts before hosted CI and place the pinned Helm executable in `PATH`; some shell contracts call `helm` directly. Preserve the assertions and select the existing Python interpreter with its required modules.


## 2026-12-02: Chart release candidate for native agents

- A parent template can render in a subchart's scope through `.Subcharts` (Helm 3.7+); `tpl` there needs Helm 3.14+. Named templates are shared, so a subchart's tpl'd value can call a parent helper that reads only global values.
- `--set list[0].field=x` replaces the whole list entry; tests that override one Secret reference need a values file with the full entry.
- A checksum of a `lookup`-kept generated value differs between install (nothing to look up) and the first upgrade; compare against a kept marker to avoid a needless restart.
- `mergeOverwrite` ignores empty values and `false`; it is not Helm's values merge.


## 2026-12-03: Chart release candidate, review fix round

- Mounting a leaf certificate Secret's `ca.crt` races its re-issue on upgrade; mount the issuing CA's own Secret.
- Compare hosts parsed from URLs (`urlParse`, lower case, default port stripped), not URL strings.
- Writing YAML lines next to a `toYaml` map hides duplicate keys; build one map and refuse a second owner.


## 2026-12-03: Header hygiene in the routes, kind gateway DNS

- `helmfile sync` with `installed: false` uninstalls that release; to leave a release alone, do not select it.
- CoreDNS `rewrite name exact A B` needs `answer auto` (or an answer rule) for resolvers that compare the answer name with the question, Go's among them.
- The chart's NATS dependency is not committed (`*.tgz` is ignored): an install from a clean tree needs `helm dependency build` first, as `ct lint` does in CI.


## 2026-12-03: IAM admin routes, HTTPS-only gateways

- Gateway API allows `ReplacePrefixMatch` only with a PathPrefix match; with a regular-expression match, Envoy Gateway's HTTPRouteFilter rewrites.
- Envoy Gateway ranks a RegularExpression rule above a PathPrefix rule in another route on the same hostname (v1.6.1 and v1.9.3).
- `make docs` under `LC_ALL=C` reorders the values table; generate the README with the normal locale.


## 2026-12-04: Final RC maintenance documentation

Pause Ready does not prove no Rollout is open. Drain Ready additionally needs no active/suspended operation grants and no parked plugin work. Use dry run smoke checks during maintenance; plan-only Deployments are new work.


## 2026-12-04: Preceding chart RC integration checks

- Parent chart versions affect the NATS bootstrap Job name as well as chart/application labels. Compare its exact spec separately and verify the name from the chart version plus rendered spec; do not normalize arbitrary resource names.
- Offline chart renders generate 16 varying fields across 9 named Secrets. Use an exact field allowance, preserve all Secret identities/static values and checksums, and verify the admission token's generated hash. With no lookup state, IAM and Data Plane admission pod annotations deliberately remain `generated`. Compare frozen component-image overrides separately from the changed default pins and the Data Plane ConfigMap checksum.
- Generate the chart README with `LC_ALL=en_US.UTF-8` for byte-identical output. `C.UTF-8` reordered 14 unchanged table rows in this environment; the normal-locale rerun restored zero tracked drift without changing templates or values.

## 2026-12-04: Console and Keycloak Gateway attachments

- Helm exposes enabled dependencies under `.Subcharts`, including each child's rendered values and labels. A parent route can share the Gateway name while retaining its child's independent overrides.
- A redirect can attach successfully while the corresponding application route has a dangling reference. Assert the serving route and its backend separately when rendering a nonstandard release name.

## 2026-12-04: Local OpenTelemetry webhook readiness

- An endpoint and a CA bundle can precede usable admission. The pinned Collector webhook supplies `spec.upgradeStrategy=automatic` on a server dry-run even though the CRD leaves that field unset.
- Helmfile invokes `presync` even for a release with `installed: false`. Omit the gate from disabled Collector configurations and use the release or environment context for the probe.

- Helmfile passes its CLI `--kubeconfig` to Helm only. Hooks inherit the Kubernetes environment and run from the state file directory. Convert explicit and inherited relative paths before Helmfile starts.
- kubectl's request timeout does not bound credential executables or the subprocess as a whole. A credential child can retain stderr after kubectl itself exits. Signal the recorded process group, then reap kubectl.
- Kubernetes treats a missing explicit kubeconfig as an error and skips missing entries in the inherited list. Kuberc can change command flags independently of kubeconfig. Use kubectl's native parser so credential policy survives any adjustment to probe options.
- Kubectl `1.35` publishes its preference reader under `alpha`, while `1.37` exposes it at the top level. The `1.34` client can apply kuberc defaults without offering either reader.

## 2026-12-04: ACME HTTP-01 and the API gateway

- An exact cert-manager solver route can outrank the redirect and still inherit the Gateway's external authentication. Check the HTTP response, the ACME order and the actual certificate served by the Gateway.
- Envoy Gateway may publish port `80` while it waits for the TLS Secret. Start the ACME check before the initial certificate exists and verify port `443` after the certificate is ready.

## 2026-12-22: OpenBao upgrades and dependencies

- A green Helm upgrade says nothing about the OpenBao version that runs. Check the label `openbao-version`.
- After a step-down it takes some seconds until a Pod has the label `openbao-active=true` again. A snapshot in that time fails and leaves an empty file.
- Tokens issued before a snapshot is restored are invalid afterwards. The services keep them until the next renewal, so restart them.
- `helm upgrade --reuse-values` also keeps the old chart defaults, image pins included. Use `--reset-then-reuse-values`.
- Generate `README.md` with `LC_ALL=C.UTF-8`. This corrects the entry that names `en_US.UTF-8`, which reorders table rows.

## 2026-12-23: CloudNativePG 1.31.0 and PostgreSQL 18.7

- The operator webhook writes its default image into a Cluster that names none. Removing `imageName` from a chart therefore means the default of the operator, and can start a major upgrade.
- Operator `1.31` sets `automountServiceAccountToken: false` on the service account of a Cluster. Operator `1.28` does not set it back, so its database Pods crash.
- CloudNativePG does not replace a database Pod that crashes. After the cause is fixed, delete the Pod.
- Helm 4 applies on the server side. A field that somebody changed with `kubectl patch` stops the deployment with a conflict, unless the value is the same.
