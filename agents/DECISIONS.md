# Decisions


## 2026-11-12: Helm database TLS defaults and certificate examples

- Preserve existing permissions, confirmation and default behavior. PostgreSQL TLS is opt-in through `DATABASE_SSLMODE`; use existing driver and certificate mechanisms.
- Catalogue filters use complete optional summaries, omit version data for core-only readers, and keep unavailable distinct from false. Verification remains unimplemented; its filter is intentionally present with an explicit limitation.

## 2026-11-13: Infracost Admin policy

- Keep the exact `/platform-settings/cost-estimation` gateway route. Remove the unreleased price-catalogue URL setting entirely; the installation credential is managed through write-only Admin settings and encrypted by DP with Vault Transit.
- Preserve all image digests and chart versions. No release/publication or backend-specific key Secret is introduced.


## 2026-11-13: Chart 0.12 public preparation

Advance chart metadata to 0.12.0 / CP appVersion4.1.0 and consolidate release notes without altering existing image pins. Final qualified public digests are a prerequisite to the final chart commit/publication; no placeholder digest is acceptable.


## 2026-11-14: Qualified pin and contract preparation

Keep the Casbin test’s exact image assertion. Update its IAM version and digest alongside the qualified component pins. Preserve `Recreate`, absence of SpiceDB runtime resources, retained rollback databases and Secrets, and explicit removal when preservation is disabled. All 18 existing contracts pass.


## 2026-12-02: Chart release candidate for native agents

- Routes are chart content, not values: copied route lists silently dropped every later route. Old route values fail rendering with a removal message.
- Generated secrets stay in `platform-orchestrator-secrets` through `lookup`. Renderers without `lookup` (helm template, Argo CD) bring their own Secrets through the existing profile `secretFiles`; no renderer detection.
- The admission token follows IAM's static token format (`SU-` and base64url); Core names IAM's fixed principal UUID, set once in values.yaml. A checksum annotation restarts IAM and the Data Plane after a new token; a kept hash of the generated token keeps it stable from install to the first upgrade.
- Self-signed installations get a chart CA (10 years, key never rotates) so agents and the Data Plane can trust one anchor; the Data Plane adds it with `SSL_CERT_DIR`, keeping the image's bundle.
- The unmerged local CA branch was left out: the chart CA supersedes its self-signed subject fix, and its local tooling is independent. The macOS trust helper now trusts the chart CA.
- Route coverage snapshots may name unreleased commits before a release; the release preflight requires the pinned tags.


## 2026-12-03: Chart release candidate, review fix round

- The chart CA is named after the chart's issuer (`<issuerRef.name>-ca`): a subchart's profile cannot compute the parent chart's full name, and the Data Plane must mount the CA's own Secret, which exists before any certificate it issues.
- Admission refusals cover what cannot work and nothing more: Data Plane without Core, Data Plane on the IAM-provisioned token without IAM provisioning, and the chart's API gateway without Envoy Gateway or HTTPS. Core or IAM ahead of the Data Plane stays allowed. A Core identity that differs from IAM's fixed principal while the Data Plane uses IAM's token is not checked: the guard would need the UUID a second time.
- Path snapshots take one source per component again, now that the Control Plane release work is one integration commit.


## 2026-12-03: Header hygiene in the routes, kind gateway DNS

- Header hygiene is a `RequestHeaderModifier` filter on every route rule to the Core backends and the runner gateway, not a ClientTrafficPolicy: a route filter applies on HTTP and HTTPS listeners, with merged or separate Gateways and on any Gateway API implementation. On Envoy Gateway with `mergeGateways`, a ClientTrafficPolicy on a Gateway whose HTTP listener shares port 80 with other Gateways is reported Invalid and leaves that listener out. One mechanism, rendered from one helper, so a new rule cannot miss it. IAM's routes keep the coverage they had under the Gateway-wide policy.
- The kind DNS step rewrites names in CoreDNS to the Envoy Service (with `answer auto`), found from the Gateway's own Service or, with `mergeGateways`, its GatewayClass's; it is a helmfile hook of envs/local only, never part of the chart.


## 2026-12-03: IAM admin routes, HTTPS-only gateways

- IAM's admin rule is a regular expression of exactly its snapshot operations, not a longer prefix: the organization segment sits between `/admin/orgs` and the operation. A rewrite after an expression match needs Envoy Gateway's HTTPRouteFilter (`ReplaceRegexMatch`), so the rule exists only with Envoy Gateway; without it the admin API is Core's alone, as the tie made it before.
- With TLS on, every chart Gateway serves HTTPS only, from one parent helper and one redirect helper. The redirect follows the plugin charts' UI redirect shape with 308 instead of 301: API clients send other methods than GET, and 308 keeps the method. The http listener stays for exact-path routes such as cert-manager's HTTP-01 solvers.
- The Console and Keycloak routes still name their Gateway after the release name; under a release name without `platform-orchestrator` they attach nowhere. Left for its own change.


## 2026-12-04: Final RC maintenance documentation

Prepare the final-RC maintenance upgrade procedure without changing chart versions, image pins, routes, values or historical RC release notes. The existing upgrade procedure remains necessary when first introducing the feature.


## 2026-12-04: Integrate the published preceding chart RC locally

Merge the preceding chart cut `94d3387f364668989f0f0c2e33395cb5a19f6c9f` into the own final-maintenance branch with a normal signed merge, preserving both histories. Public tag `v0.13.0-rc.1` has signed tag object `2eafad12a92fdeb57519a005cf8e9bb927e3cb90` and resolves to that exact source. Keep its published versions and digest pins unchanged; the prepared maintenance procedure still waits for the compatible final component set.

Qualify this integration with the existing chart contracts and a precise source-render comparison. Local Helm `4.3.2` differs from CI's pinned `4.3.0`; record that limit explicitly. Public tag/release metadata proves source identity and publication state, not consumption or qualification of the published chart and image artifacts. Earlier source-cluster and source-CLI receipts remain bound to their frozen chart and fixture identities.

## 2026-12-04: Console and Keycloak Gateway attachments

- Own both HTTPRoutes in the parent chart. It names the Gateways using the parent fullname, while Helm subchart contexts continue to supply Console and Keycloak resource identity and route values.

## 2026-12-04: Local OpenTelemetry webhook readiness

- Gate the Collector's default and local Helmfile sync after the Operator dependency. The existing Operator namespace is available before the Collector namespace is created. The server dry-run must show the `upgradeStrategy` default applied by Operator `v0.144.0`. Keep the production and disabled-state hook behavior scoped to their existing deployment workflow.
- Retry discovery, registration and identified Collector webhook startup failures within a 120-second budget. Report admission rejection, permission failure and other API errors immediately.

- Use `scripts/helmfile-sync.sh` for gated local and default deployments. It normalizes the Helmfile kubeconfig flag into the shared environment and blocks Helm-only cluster overrides. The Collector hook refuses unverified direct invocations before making its own API call.
- Enforce the probe deadline in the Python standard library. One kubectl process group covers API discovery, admission, and its exec credential helpers.
- Require a readable explicitly selected kubeconfig before invoking Helmfile. Pass the explicit path to both clients to retain strict loading if the file disappears. The Collector probe uses a private kuberc snapshot with credential policy preserved and without user command defaults or aliases.
- Select the native `kuberc view` command when available. Try `alpha kuberc view` only when the top-level command is unknown. A client with active preferences and no native reader stops before the probe.

## 2026-12-04: ACME HTTP-01 and the API gateway

- Keep the API gateway's IAM external authentication for routes attached by the chart and by operators. Recommend a solver such as DNS-01 for the API hostname. The HTTP-01 example selects the Console and Keycloak hostnames explicitly.
- Document Envoy Gateway `v1.8.0` as a historical redirect and ACME fixture result. The chart continues to use `v1.9.3` in its local environment and the historical `v1.8` line is end of life.

## 2026-12-22: OpenBao upgrades

- The setup hook restarts outdated OpenBao Pods itself, the active one last. The StatefulSet uses `OnDelete`, so the pin alone changes nothing that runs.
- `podManagementPolicy: Parallel` is set in the Helmfile and not per environment. The field is immutable, and own values must not have to know about it.
- The hook never initializes OpenBao while `openbao-keys.json` exists. The file holds the only unseal key.
- `production` disables standby reads. The services read what another service has just written.
- OpenBao metrics stay off. The old setting was at a place that the OpenBao chart ignores, so they were never active.

## 2026-12-23: CloudNativePG 1.31.0 and PostgreSQL 18.7

- The chart names the PostgreSQL image. An operator update must not change the major version of the data.
- The Helmfile gives the operator the same image as its default. When Helm rolls back to a chart without an image, the operator fills in its default, and its own default is PostgreSQL 19.
- `smartShutdownTimeout: 0` is the default of the new operator for new Clusters. Existing Clusters keep 180 seconds, in which PostgreSQL refuses connections and waits for the services.
- The 2 short restarts with 1 instance stay. The annotation `cnpg.io/reconcilePodSpec` can save one, but it is one more step for about 13 seconds.
- The way back keeps the new operator. The old one leaves its database Pods without a service account token.
