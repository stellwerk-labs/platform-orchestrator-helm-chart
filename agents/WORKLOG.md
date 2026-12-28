# Worklog


## 2026-11-12: Helm database TLS defaults and certificate examples

- Implemented the requested local change with targeted tests and documentation. Independent planning, green and final clean-code reviews passed after correcting partial-summary availability and removing an unsupported mTLS mount example.
- TLS configuration was exercised against real PostgreSQL; UI and complete-history/permission boundaries were tested. Hosted release qualification and immutable public schema/image pins remain pending. No public publication or live deployment is established by this local checkpoint.

## 2026-11-13: Infracost Admin policy (uncommitted)

- Removed the unreleased price-catalogue ConfigMap setting and regenerated chart documentation; preserved the exact cost-estimation route, all versions and image pins.
- `make docs`, `helm lint charts/platform-orchestrator` and `helm template cost-policy charts/platform-orchestrator` passed. See `DECISIONS.md` and `LEARNINGS.md`; campaign evidence is `INFRACOST-BACKEND-EVIDENCE.md`.


## Managed logs, 2026-11-13

Clarified CORS release notes: DecryptKey header supports legacy caller-owned clients; new Console uses automatic reads without that header. No chart templates, defaults or package inputs changed.


## 2026-11-13: Chart 0.12 preparation

Prepared metadata and release guidance for TLS, optional customer Infracost credentials, managed log permissions and Vault Transit identity recovery. Preserved existing public image pins pending qualified digests. See DECISIONS.md and LEARNINGS.md; full packaged final-set qualification remains pending.


## 2026-11-14: Qualified pin and contract preparation

Updated 4 qualified public component pins in 5 locations and regenerated the README. All 18 existing CI contract entrypoints passed with Helm `4.3.0`, Python `3.13.1` and GNU `sha256sum`. The Casbin test now expects the qualified IAM `2.8.1` image; all migration and rollback assertions remain. The original failed expectation and independent planning, green and final reviews are retained in the release campaign. The DP pin, final package, commit and publication await qualification of the original DP `4.4.0` artifacts.


## 2026-11-14: Final local source

Prepared the final Data Plane `4.4.0` pin from the published index `cdab42c0f86ec742a8298e4e776c82c170eae4fff1df4cc6011e04165a3b4903`. Its independent original consumer remains a publication hold. Release notes now describe the pinned component set and link the Runner’s existing, version-scoped vendor security disposition. Documentation generation, Helm `4.3.0` lint, release-note Markdown lint and whitespace checks passed. Commit locally for exact source/package comparison; public source, tag, chart and deployment remain held for the required artifact qualifications.


## 2026-12-02: Chart release candidate for native agents (local, unpublished)

Built the native agent path on `feat/pipelines-rc-chart-20261202` from `v0.12.4`, following the chart RC design: route table in `files/api-routes.yaml` (refactor proven render-identical against `v0.12.4`), hand-over, pipeline and job Runner routes, route values refused, tpl on profile fields, a chart CA for self-signed installations, Data Plane trust of that CA, the runner gateway's Data Plane authority, a generated pipeline signing key, admission on by default with IAM's admission principal, install notes, gateway header hygiene and an OpenAPI route coverage test. Release pins, `Chart.yaml`, release notes and the local kind DNS step are left to the release cut. Every new branch has default, override and refusal tests; each new assertion was proven by a mutation. See DECISIONS.md and LEARNINGS.md.


## 2026-12-03: Chart release candidate, review fix round (local, unpublished)

Acted on an independent clean-code review: routes attach to the Gateways under any release name; the Data Plane trusts the chart CA's own Secret (no upgrade race; CA now `<issuerRef.name>-ca`) and keeps the image's certificate directory; the admission guard moved to `templates/validate.yaml` and refuses half-enabled admission, any spelling of the API host and an API gateway without HTTPS; profile pod annotations are one map with named owners; the route coverage test also checks every rule reaches an operation; path snapshots come from the Control Plane integration commit and the newer Data Plane commit, one source each. Docs wording fixed. See DECISIONS.md and LEARNINGS.md.


## 2026-12-03: Header hygiene in the routes, kind gateway DNS, first cluster rehearsal (local, unpublished)

- `a60dfa8` moves header hygiene from one ClientTrafficPolicy per Gateway into every rule of the routes to the Control Plane, the Data Plane (with OIDC), IAM and the runner gateway, through one helper (`platform-orchestrator.routeRule`). Rendered output differs from the parent only by the appended filter and the two policies that are gone. Each new assertion of `gateway-header-hygiene-contract_test.sh` was proven by a mutation (8).
- `f8f53d6` is design commit 11: `scripts/kind-gateway-dns.sh` adds one CoreDNS rewrite per Gateway listener hostname to the Envoy Service in front of that Gateway; helmfile runs it after the chart where `kindGatewayDNS` is set (envs/local). Its contract test was proven by 11 mutations.
- `935741e` follows a review: the DNS script names the Gateway without an Envoy Service, and the test's check that only envs/local sets the flag can fail now (a negated command never trips `set -e`).
- `d0f6864` corrects the docs: Console Administration tabs (Maintenance, Job Runners), maintenance off before the plan-only check (the Data Plane refuses Deployments during maintenance; a plan asks Core for no admission), and the plugin CA rule of Control Plane 4.2.0-rc.3.
- The cluster rehearsal (`release cluster-rehearse` in stellwerk-release, `examples/cluster-rehearsal-20261203.toml`) installs this chart on kind and checks the 11 points of the chart report; logs under `release-state/logs/cluster-rehearsal-20261203/`.
- Checks: the 25 contract steps of `lint-test.yaml` and `ct lint --all` green at every commit, with `LC_ALL=C PYTHONDONTWRITEBYTECODE=1`.


## 2026-12-03: IAM admin routes, HTTPS-only gateways (local, unpublished)

- `464a1ab` routes IAM's admin operations to IAM: its rule matches exactly the five operations below `/admin/orgs/<org>/` from IAM's OpenAPI snapshot and rewrites through an Envoy Gateway HTTPRouteFilter; Core keeps the `/admin/orgs` prefix. A probe on kind showed the expression outranking the prefix on Envoy Gateway v1.6.1 and v1.9.3, with no RouteRulesOverlap condition. 11 mutations.
- `669bd73` serves the gateways over HTTPS only when TLS is on: routes attach to `https`, each Gateway's `http` listener carries one 308 redirect. New `gateway-https-redirect-contract_test.sh`, 10 mutations. Docs: README, guide, release notes.
- Checks: 26 contract steps and `ct lint --all` green. The cluster rehearsal on the final candidate set checks both live.


## 2026-12-04: Final RC maintenance documentation

2026-12-04: Added docs/maintenance-levels.md and linked it from docs/agent-runners.md. The procedure explicitly says prepared for final RC, distinguishes the first upgrade, documents pending journal recovery and compatible restore limits. make lint passed for all 5 charts; no chart payload or dependency changes. Fresh documentation review pending with the public docs slice.

Fresh final documentation review approved the corrected UI labels and explicit first-upgrade precondition. All 5 charts passed make lint; diff check clean. No chart payload change.


## 2026-12-04: Local integration of the published preceding chart RC

- Signed merge `02414371be0bd445add4a369fcab64b6b408409b` integrates preceding chart source `94d3387f364668989f0f0c2e33395cb5a19f6c9f` into the final-maintenance documentation branch without rewriting either history. The public signed tag object `2eafad12a92fdeb57519a005cf8e9bb927e3cb90` (`v0.13.0-rc.1`) matches the local object and resolves to that source. No publication or protected train/fixture mutation occurred.
- `make lint` passed for all 5 charts; all 26 exact CI contract entrypoints passed. `LC_ALL=en_US.UTF-8 make docs` reproduced the committed documentation with zero drift. The initial `C.UTF-8` drift was independently checked as 14 unchanged table rows reordered. Local Helm was `4.3.2`, while CI pins `4.3.0`; helm-docs was `1.14.2`, chart-testing `3.15.0`, and the existing system Python/PyYAML ran the Python contracts.
- Both old/new renders contained 71 resources. With the same frozen source-image overrides, differences were exactly 21 chart labels, 21 application labels and the NATS bootstrap Job's version/spec-derived name; its raw spec was identical. Default renders additionally changed exactly 6 image references and the independently verified Data Plane ConfigMap checksum. Only 16 explicitly named generated Secret fields were excluded, with the admission token hash and generated annotation state checked separately.
- Fresh planning and green reviews passed (5 concepts). Evidence, signatures, source archives, manifests and comparison scripts are recorded in the coordinator campaign's `chart-integration/INTEGRATION-RECEIPT.json`. See `DECISIONS.md` and `LEARNINGS.md` for the source/evidence boundary and reproducibility details. The coordinator's earlier `44/44` source-cluster and `11/11` source-CLI setup/domain checks remain bound to frozen chart `c4302cb` and their recorded source images/fixtures. This integration does not rerun them or qualify public chart/image artifacts.

## 2026-12-04: Console and Keycloak Gateway attachments

- Moved the Console and Keycloak HTTPRoute templates into the parent chart and attached them using the parent fullname. The render contract covers release and chart overrides, child identity and labels, Console values and CSP, listener combinations, and disabled resources. Against `fccc7ae` it reproduces the missing Console route on the nonstandard release's Gateway.
- All 26 CI contract entrypoints, `make lint`, `make template` and `make docs` passed. The existing qualification covers Envoy Gateway `v1.9.3`. On `v1.6.1` the 308 route is rejected and plain HTTP stays closed. Intermediate versions and ACME HTTP-01 issuance await separate checks. See `DECISIONS.md` and `LEARNINGS.md`.

## 2026-12-04: Local OpenTelemetry webhook readiness

- Replaced the Vault-coupled Operator `postsync` with a Collector `presync` in default and local environments. Removed the old `autoInitVault` state values, whose sole reader was the readiness check. The Operator dependencies and pinned versions are unchanged.
- A disposable Kubernetes `v1.37.0` cluster ran cert-manager `v1.19.2` and Operator chart `0.105.0`. The probe exited immediately on admission denial, insufficient RBAC and API connection failure. It recovered in 18 seconds after an outage, required actual webhook mutation after admission registration, and stopped an unavailable call in 104 seconds. Helmfile server dry-runs used the CLI context and environment context against a decoy current context.
- No Collector namespace or probe persisted. Removed the fixture and its kubeconfigs. A global Helmfile `--namespace` override fails dependency resolution on both source revisions. Evidence is in the coordinator campaign's `takeover/chart-maintenance/` directory. See `DECISIONS.md` and `LEARNINGS.md`.

- The first-green review showed that `helmfile --kubeconfig` could select a different cluster from the hook. Updated both Make deploy targets and the direct deployment entry point. The real Helmfile loopback fixture verifies repeated and empty kubeconfig options, relative inherited files, blocked Helm overrides, and read-only template behavior.
- Replaced the Bash probe with a Python 3 standard-library process deadline. The loopback test uses real kubectl and a stalled exec credential helper with a descendant. It verifies the 15-second process limit and cleanup on TERM and INT after kubectl exits. All 26 CI chart contracts, Make lint/template/docs and ShellCheck passed. The earlier real Operator admission evidence remains bound to `f22f198`.
- Closed the remaining target cases against real Helmfile and kubectl. An inaccessible explicit kubeconfig fails before Helmfile starts. A kuberc `create` override cannot redirect the probe. The loopback tests verify that `DenyAll` and a nonmatching `Allowlist` deny plugin execution and a matching allowlist entry permits it.
- Added the native alpha kuberc reader for kubectl `1.35`. The real target and credential policy contracts pass on `1.35.0` and `1.37.2`. A checksum-verified `1.34.0` refused active preferences before its API request and reached the configured loopback server without active preferences.

## 2026-12-04: ACME HTTP-01 and the API gateway

- Envoy Gateway `v1.9.3` and `v1.8.0`, cert-manager `v1.19.2`, Pebble `2.8.0` and kind Kubernetes `v1.35.0` (arm64) issued the Console and Keycloak certificates from the chart's HTTP-01 listeners. Verified the served leaf against each chart TLS Secret and the Pebble CA. Unmatched HTTP requests kept the path and query on `308` before and after the solve.
- The API solver route attached successfully and inherited the default IAM policy. Its unauthenticated request returned `401` while its Certificate stayed pending. Verified the same status from the actual IAM HTTP handler separately. Updated the chart and release notes to explain the limit and corrected the Console and Keycloak solver example. See `DECISIONS.md` and `LEARNINGS.md`.
- `make lint`, repeatable `make docs`, the issuer contracts and the redirect contract passed. Parsed values, full default and fixture renders, and the 20 live routing and Certificate objects match the pre-documentation source. The render comparison masks only the known generated Secret fields.

## 2026-12-22: Vault paths, OpenBao 2.7.4 and chart 0.14.0

- Added `VAULT_AUTH_MOUNT`, `VAULT_KV_MOUNT` and `VAULT_TRANSIT_MOUNT` and `docs/external-vault.md`. Tested on an amd64 cluster against HashiCorp Vault `2.2.1` with renamed mounts, minimal policies, and both `kubernetes` and `jwt` sign-in. The private CA example was checked with the Control Plane's base image.
- Updated OpenBao `2.4.0` to `2.7.4`. A disposable kind cluster ran the upgrade with 1 and 3 replicas, a second sync, a lost volume, an installation without high availability, and the complete way back from the release notes.
- Updated Envoy Gateway to `1.9.5`, cert-manager to `1.19.6`, NATS to `2.14.11` and Helm in CI to `4.3.3`. All CI contracts and `ct lint` passed. See `DECISIONS.md` and `LEARNINGS.md`.

## 2026-12-23: CloudNativePG 1.31.0 and PostgreSQL 18.7

- Updated the operator `1.28.0` to `1.31.0` and pinned PostgreSQL `18.7` in `cnpg-databases.cluster.imageName`. Until now the operator chose the version.
- A disposable kind cluster with Kubernetes `v1.35.8` ran the upgrade from chart `0.13.2` with restored databases, with 1 and 3 instances, the way back from the release notes, and fresh installations.
- New `postgres-image-contract_test.sh`, 3 mutations caught. All CI contracts and `ct lint` passed. See `DECISIONS.md` and `LEARNINGS.md`.

## 2026-12-25: Acceptance of chart 0.14.0 in kind, Kubernetes 1.37.0

- Installed `0.13.2` as a customer does, used it, upgraded with the release notes, went back and forward again. Data equal each time, API away 107, 47 and 41 seconds.
- Installed `production` from zero on 3 nodes and upgraded an existing one with 3 OpenBao and 3 NATS servers.
- Fixed: the NATS placement rule in `production` also matched `nats-box`, so with 3 nodes one server stayed Pending. New check in `nats-bootstrap-contract_test.sh`.
- Fixed: `helmfile.yaml.gotmpl` did not name the NATS repository, so a new machine could not deploy.
- Fixed: the smoke test in `test/` used provider `1.x` and unversioned Modules, which Core refuses. Its `terraform destroy` is still untested.
