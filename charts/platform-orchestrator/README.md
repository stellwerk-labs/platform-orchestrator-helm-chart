# platform-orchestrator

Platform Orchestrator

Chart `0.14.0` pins Control Plane `5.1.0`, Data Plane `5.1.0`, IAM `2.9.1`,
Runner `3.4.2`, Console `1.9.0` and Keycloak `26.8.4`. See the
[release notes](../../docs/releases/v0.14.0.md) for upgrade and rollback steps.
Provider retirement requires explicit activation. See the
[activation guide](../../docs/provider-retirement.md).

Back up all installation databases and test restoration before upgrading.
Reverting only images or a Helm revision over newer schemas is not a supported
recovery procedure. The existing Keycloak and NATS security guidance still
applies; see the [security maintenance guide](../../docs/security-maintenance.md).

## Architecture

The chart deploys the following components:

| Component | Subchart | Description |
|-----------|----------|-------------|
| **Control Plane** | `backend-module` (alias) | Manages orgs, projects, environments, modules, and runners |
| **Data Plane** | `backend-module` (alias) | Handles deployments, active resources, and logs |
| **IAM** | `backend-module` (alias) | Authentication, authorization, SSO, and user management |
| **Console** | `console` | Web-based UI |
| **PostgreSQL** | `cnpg-databases` | CloudNativePG-managed PostgreSQL cluster |
| **NATS JetStream** | `nats` | Durable command and event broker |
| **Runner gateway** | runner image | Outbound HTTPS interface for agents and deployment Jobs |
| **Keycloak** | `keycloak` | Identity provider and SSO |

## API routes

The chart routes the public API of the Control Plane, Data Plane and IAM on
`global.gatewayApi.backend.hostname`. The route table is part of the chart
(`files/api-routes.yaml`) and matches the component versions the chart pins,
so an upgrade brings every route its components serve. Routes are not values:
since chart 0.13.0, rendering fails while `control-plane`, `data-plane` or
`iam` still set `gatewayApi.route`, or `data-plane` sets
`gatewayApiOidc.route`. Remove these keys from your values. The observation
routes for observer plugins are always on; the former
`control-plane.gatewayApi.route.observation.enabled` switch no longer exists.
Every route to the Control Plane, the Data Plane (including OIDC discovery),
IAM and the runner gateway applies header hygiene: it removes the request header
`Po-Org-Id`, which no product component sends, on every listener it serves.

With TLS on (a Gateway's `https: true`), the API, the Console, OIDC discovery
and Keycloak application routes use the Gateway's `https` listener. The `http`
listener defaults to a 308 redirect to the same URL on HTTPS (route
`<Gateway>-redirect`). Configure clients with `https://`. With HTTP enabled and
`https: false`, the application routes serve HTTP directly. The redirect
requires Envoy Gateway support for status 308 (see the prerequisites).

Exact cert-manager HTTP-01 challenge paths take precedence over the redirect.
Enable Gateway API support in cert-manager and use the enabled Console and
Keycloak `http` listeners for these challenges. On the API gateway, the
default IAM external authentication also applies to the solver route, so the
unauthenticated challenge gets HTTP `401`.

For ACME on the API gateway, configure a solver such as DNS-01 and select it for
the API hostname with `selector.dnsNames`. To configure the chart's ACME issuer,
set `global.certificates.issuer.type: acme` and configure the solvers in
`global.certificates.issuer.acme.solvers`. Give an optional OIDC hostname its own
matching ACME solver. To use an existing issuer, such as your CA issuer, set
`global.certificates.createIssuer: false` and set `global.certificates.issuerRef`
to that issuer. To manage Gateway TLS externally, supply all referenced TLS
Secrets and set `global.certificates.enabled` and
`global.certificates.createIssuer` to `false`.
[cert-manager solver selection](https://cert-manager.io/docs/configuration/acme/#dns-names)

## Native plugin configuration

The `control-plane.configurationProfiles.nativePluginEntitlements`
profile is disabled by default and does not enable a plugin. When explicitly
enabled alongside the native gateway, it mounts a public issuer trust document
and signed offline licence bundle into Core. It never mounts an issuer private
key and does not send these documents to the plugin, Data Plane, IAM or Console.
Production mode rejects development trust. Development-mode installations must
explicitly select `PLUGIN_ENTITLEMENT_MODE: development`.

The existing `secretFiles` adapter uses read-only single-file `subPath` mounts.
Keep the `/etc/stellwerk/entitlements` paths: the strict Core reader rejects
symlinks, including projected-Secret directory paths and common `/var/run`
aliases. Use versioned Secret names and roll Core after a trust or bundle
change; `subPath` mounts do not refresh in place. Secrets contain only public
issuer keys and signed documents, never the signing key. Expiry and revocation
stop new work while preserving previously activated read and recovery access
under the existing permissions.

With the plugin host on (`nativePluginGateway`), Control Plane uses
`PLUGIN_CA_FILE` as the sole trust bundle for plugin backend connections.
Set it to `plugin-ca.pem` in the Secret for the profile's `native-plugin-ca`
entry.
A plugin backend whose certificate another CA issued, a public one included,
is refused. An empty `plugin-ca.pem` stops the Control Plane at startup. To run
without a plugin CA, set `PLUGIN_CA_FILE: ""` in the profile's `config` and
leave the `native-plugin-ca` entry out of its `secretFiles`; Core then verifies
plugin backends against the platform's trust roots.

IAM authorises the Plugin Manager API. Name its operators as comma-separated
user IDs in `iam.config.PLUGIN_MANAGER_WRITERS` (manage plugins, includes read)
and `iam.config.PLUGIN_MANAGER_READERS` (read only). Both are empty by default,
so nobody can manage plugins until they are set. IAM refuses to start if either
lists a service user.

Plugin pages also require an operator-reviewed Console CSP allowance. Set
`console.gatewayApi.route.pluginUiOrigins` to the exact HTTPS origins declared
by the installed plugins, for example `["https://addons.example.com"]`.
The default empty list preserves the stock policy. Entries use separate DNS
hostnames and optional non-default ports; wildcards, credentials, paths, query
strings, fragments, duplicate origins and the Console hostname are rejected.
This grants framing only, without adding script or network permissions. Each
plugin runtime must independently restrict `frame-ancestors` to the Console
origin, and the host still validates every bridge message and operation.

Plugin UIs must also stay outside the API's credentialed scope, so that only
the Console can act with the user's session. IAM sets the session cookie with
`Domain=` the API hostname (`global.gatewayApi.backend.hostname`), which sends
it to that hostname and every subdomain, and the API's CORS policy answers the
origins in `global.gatewayApi.backend.cors.allowOrigins` with credentials
(`allowCredentials: true` by default). The chart therefore rejects a plugin UI origin on the API hostname or one of its
subdomains (any port), and a plugin UI origin that an `allowOrigins` entry
matches. Envoy Gateway turns each `*` of an entry into the regex `.*` and
matches the whole origin, so the default `https://*.platform-orchestrator.local`
admits every HTTPS origin under that domain without a port. Before adding plugin
UI origins, list the exact Console origins, for example:

```yaml
global:
  gatewayApi:
    backend:
      hostname: api.example.com
      cors:
        allowOrigins: ["https://console.example.com"]
    frontend:
      hostname: console.example.com
console:
  gatewayApi:
    route:
      pluginUiOrigins: ["https://rollouts.example-addons.com"]
```

A separate registrable domain for plugin UIs, as above, also keeps them from
setting cookies for a parent domain they would share with the API. The CORS
default stays unchanged for installations without plugin UIs.

## Plugin workload identity (v1alpha)

Plugin workloads authenticate to Core with short-lived IAM tokens obtained by
exchanging their projected Kubernetes ServiceAccount token, not with static
service-user tokens. The exchange is off by default and the chart then renders
no IAM configuration or RBAC for it. Enabling it needs an IAM image that
contains the v1alpha workload token exchange.

1. Enable `iam.configurationProfiles.pluginWorkloadIdentity` and set
   `PLUGIN_WORKLOAD_TOKEN_ISSUER` to the cluster's ServiceAccount issuer, the
   `issuer` field of `kubectl get --raw /.well-known/openid-configuration`.
   Set `PLUGIN_WORKLOAD_BINDING_WRITERS` to the IAM principal ID of the
   installation controller. Only listed principals hold the platform-level
   permission `plugin_workload_binding_write`; organization roles cannot grant
   it. IAM reads `https://kubernetes.default.svc/openid/v1/jwks` with its own
   ServiceAccount token and the cluster CA. The chart mounts that token and
   binds IAM's ServiceAccount to the built-in read-only ClusterRole
   `system:service-account-issuer-discovery`, which Kubernetes also grants to
   all ServiceAccounts by default; nothing else is granted.
2. The plugin's identity is a platform principal: an IAM service user that
   belongs to no organization and holds no roles, so one principal serves every
   organization enabled for the installation. Create it together with its
   binding in step 3. Service users that hold roles get no workload
   credential, and organization service users cannot be bound. A principal
   with a static token for the Data Plane admission checker is managed under
   `/platform-principals` by holders of `plugin_workload_binding_write`.
3. As the installation controller, create the binding with
   `POST /plugin-workload-bindings` and `issuer`, `namespace`,
   `service_account`, `audience`, `platform_principal` (`display_name`; or
   `service_user_id` of an existing unbound platform principal), `plugin_id`
   and `installation_id`, the UUID Core assigned with
   `POST /plugin-installations`. A ServiceAccount and a service user each
   have at most one binding. `DELETE /plugin-workload-bindings/{bindingId}`
   revokes it; the next request with any token issued for it fails, and the
   principal stays so a new binding can name it. Only
   then record the principal on the installation with
   `PUT /plugin-installations/{id}/identity`: Core refuses it with
   `409 plugin_workload_binding_missing` unless IAM binds exactly that plugin
   ID, installation UUID and platform principal.
4. Run the plugin runtime under exactly that ServiceAccount with a projected
   token volume whose `audience` equals the binding's `audience` (and no other
   audience) and whose `expirationSeconds` is at most 600. The runtime posts it
   to `POST /auth/plugin-workload-token` (RFC 8693 field names) and sends the
   returned `PWT-` token as `Authorization: Bearer`. Tokens are valid for at
   most `PLUGIN_WORKLOAD_TOKEN_TTL` (15 minutes) and never longer than the
   projected token; a deleted Pod's token stays valid until it expires.

Where IAM cannot reach the API server, export the key set with
`kubectl get --raw /openid/v1/jwks`, store it as `jwks.json` in a Secret,
enable `iam.configurationProfiles.pluginWorkloadStaticJWKS` with that Secret
name and set `serviceAccountIssuerDiscovery: false`. The file is a `subPath`
mount: roll IAM after the cluster rotates its signing keys.
`PLUGIN_WORKLOAD_STATIC_TOKEN_ADAPTER: v1alpha` keeps static tokens of bound
service users usable during a migration only; leave it empty in production.

## Native agents and Deployment admission

A fresh installation is ready for native agents. The chart generates the
Data Plane's pipeline signing key and the Deployment admission token once and
keeps them; IAM provisions the admission principal from that token under a
fixed UUID; Core admits only that principal; and the Data Plane calls Core at
`https://<global.gatewayApi.backend.hostname>` for every Deployment, so its
pods must reach that address. The install notes print the runner gateway URL,
the CA and the verification key an agent needs. See
[Agent Runners with the chart](../../docs/agent-runners.md) for the upgrade
steps, rotation, your own principal or Secrets, and job Runner retirement.

The chart keeps generated values with Helm's `lookup`. `helm install`,
`helm upgrade`, helmfile and tools that run Helm's install and upgrade (such
as the Terraform Helm provider or Flux) can use them. `helm template`, and
GitOps tools that render with it (such as Argo CD), regenerate them on every
render: bring your own Secrets for the signing key and the admission token
there, as the guide shows.

## Prerequisites

- Kubernetes 1.27+
- Helm 3.14 or later
- [cert-manager](https://cert-manager.io/) (for TLS certificates)
- [Gateway API CRDs](https://gateway-api.sigs.k8s.io/) and a gateway controller (e.g., Envoy Gateway).
  The Helmfile installs Envoy Gateway v1.10.1 with Envoy Proxy v1.40.2. The HTTP to HTTPS redirect
  requires status 308 support. On v1.6.1, Envoy rejects the redirect route and
  returns 404 for unmatched plain HTTP requests. HTTPS routes still serve
  traffic. The historical v1.8.0 release also passed the redirect and Console
  and Keycloak HTTP-01 checks on kind Kubernetes v1.35.0 (arm64) with
  cert-manager v1.19.2. The v1.8 line is end of life.
- [CloudNativePG Operator](https://cloudnative-pg.io/) (if using the in-cluster PostgreSQL).
  Chart 0.14.0 is tested with v1.31.0.
- OpenBao or HashiCorp Vault (external dependency), see [Use your own Vault](../../docs/external-vault.md)

## Installation

```bash
helm install platform-orchestrator ./charts/platform-orchestrator \
  --namespace platform-orchestrator \
  --create-namespace \
  -f my-values.yaml
```

Upgrading from a SpiceDB-based installation causes a short IAM outage. The IAM
Deployment uses `Recreate`, and its first replacement Pod serializes, resumes,
and verifies the database migration before becoming ready. Back up PostgreSQL
and read the [upgrade procedure](../../docs/migrations/spicedb-to-casbin.md)
before upgrading from a SpiceDB-based release.

The generated shared NATS token is for local bootstrap. Production deployments
should supply scoped internal service credentials with a defined issuance,
rotation, and revocation process. Runners receive only HTTPS credentials.

The NATS bootstrap Job creates or updates the JetStream streams and object
stores. It belongs to the release: the completed Job stays, and Helm replaces
it when the chart version or the Job's settings change. To run it again with
unchanged settings, for example after it failed or after NATS lost its
storage, delete the Job and run `helm upgrade` again.

Each backend renders one Service at its existing name. `service.createHeadless`
selects headless mode (`type: ClusterIP`, `clusterIP: None`) for that Service;
it does not create an additional Service. The Data Plane enables this by
default, retaining its configured headless DNS name. With the flag disabled,
the Service uses `service.type` normally. Changing mode on an existing Service
requires an explicit operator-managed migration because Kubernetes does not
allow its primary `clusterIP` to change in place. The chart does not delete or
recreate Services automatically.

Set `data-plane.config.RUNNER_GATEWAY_URL` to the public HTTPS URL that ECS and
other runners outside the cluster can reach. Keep
`RUNNER_GATEWAY_INTERNAL_URL` on the namespace-qualified gateway Service for
Kubernetes Jobs created inside this cluster. A short Service name resolves in
the Job's namespace, which need not be the Orchestrator namespace. The default
assumes release and namespace `platform-orchestrator`; override it with
`http://<gateway-service>.<orchestrator-namespace>.svc:8080/runner-gateway` for
another installation. When the API hostname changes, update the public runner
gateway URL with it.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| cnpg-databases | object | `{"enabled":true}` | CNPG PostgreSQL databases subchart |
| cnpg-databases.admin | object | `{"passwordSecretKey":"password","passwordSecretName":"postgres-admin-secret","username":"postgres"}` | Initial admin/superuser credentials |
| cnpg-databases.admin.passwordSecretKey | string | `"password"` | Key within the secret containing the password |
| cnpg-databases.admin.passwordSecretName | string | `"postgres-admin-secret"` | Secret name containing the superuser password |
| cnpg-databases.admin.username | string | `"postgres"` | Superuser username |
| cnpg-databases.cluster | object | `{"imageCatalogRef":{},"imageName":"ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie@sha256:2c01920338218c98ca3187ab7a7af35e2398dce8cfda934c37defffbb602843c","instances":1,"storageClass":"standard","storageSize":"1Gi"}` | Cluster settings |
| cnpg-databases.cluster.imageCatalogRef | object | `{}` | ImageCatalog or ClusterImageCatalog reference. When set, the chart uses it instead of imageName. |
| cnpg-databases.cluster.imageName | string | `"ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie@sha256:2c01920338218c98ca3187ab7a7af35e2398dce8cfda934c37defffbb602843c"` | PostgreSQL image. Keep the existing major version of an installed cluster. |
| cnpg-databases.cluster.instances | int | `1` | Number of PostgreSQL instances |
| cnpg-databases.cluster.storageClass | string | `"standard"` | Storage class name |
| cnpg-databases.cluster.storageSize | string | `"1Gi"` | PVC storage size per instance |
| cnpg-databases.databases | list | `[{"name":"orchestrator-controlplane","owner":"controlplane_user","passwordSecretKey":"password","passwordSecretName":"controlplane-db-secret"},{"name":"orchestrator-dataplane","owner":"dataplane_user","passwordSecretKey":"password","passwordSecretName":"dataplane-db-secret"},{"name":"orchestrator-iam","owner":"iam_user","passwordSecretKey":"password","passwordSecretName":"iam-db-secret"}]` | List of databases to create |
| cnpg-databases.enabled | bool | `true` | Enable the in-cluster PostgreSQL database (disable to use external DB) |
| cnpg-databases.postgresql | object | `{"logStatement":"none","maxConnections":"100","sharedBuffers":"256MB"}` | PostgreSQL server parameters |
| cnpg-databases.postgresql.logStatement | string | `"none"` | Statement logging level (none, ddl, mod, all) |
| cnpg-databases.postgresql.maxConnections | string | `"100"` | Maximum number of concurrent connections |
| cnpg-databases.postgresql.sharedBuffers | string | `"256MB"` | Shared buffer size |
| console | object | `{"config":{"CONFIG_CAT_SDK_KEY":"","DATADOG_CLIENT_TOKEN":"","DEPLOYMENT_MODE":"self-hosted","GOOGLE_CLIENT_ID":"","MICROSOFT_CLIENT_ID":""},"image":{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-frontend","tag":"v1.8.0@sha256:5de84243d1aa6a48ee7f3917d5c1ab80a1a59a0f8e4d13101d12bf97276961fc"}}` | --------------------------------------------------------------------------- The web-based UI for the Platform Orchestrator. |
| console.affinity | object | `{}` | Pod affinity rules |
| console.config | object | `{"CONFIG_CAT_SDK_KEY":"","DATADOG_CLIENT_TOKEN":"","DEPLOYMENT_MODE":"self-hosted","GOOGLE_CLIENT_ID":"","MICROSOFT_CLIENT_ID":""}` | Configuration environment variables (injected via ConfigMap) |
| console.config.CONFIG_CAT_SDK_KEY | string | `""` | ConfigCat SDK key for feature flags (leave empty to disable) |
| console.config.DATADOG_CLIENT_TOKEN | string | `""` | Datadog client token for RUM monitoring (leave empty to disable) |
| console.config.DEPLOYMENT_MODE | string | `"self-hosted"` | Deployment mode identifier |
| console.config.ENVIRONMENT_NAME | string | `"production"` | Environment name |
| console.config.GOOGLE_CLIENT_ID | string | `""` | Google OAuth client ID for social login button (leave empty to hide) |
| console.config.MICROSOFT_CLIENT_ID | string | `""` | Microsoft OAuth client ID for social login button (leave empty to hide) |
| console.envFromSecrets | list | `[]` | Names of secrets to load as environment variables via envFrom |
| console.gatewayApi | object | `{"route":{"matches":[{"path":{"type":"PathPrefix","value":"/"}}],"pluginUiOrigins":[]}}` | Gateway API HTTPRoute configuration (created when global Gateway API is enabled) |
| console.gatewayApi.route.pluginUiOrigins | list | `[]` | Exact HTTPS plugin UI origins allowed by Console CSP frame-src. Use separate DNS hostnames and optional non-default ports; wildcards, credentials, paths, queries, fragments, and duplicate origins are rejected, as are the Console hostname, the API hostname and its subdomains (they receive the session cookie) and origins that `global.gatewayApi.backend.cors.allowOrigins` matches. Empty keeps the stock policy. |
| console.image | object | `{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-frontend","tag":"v1.8.0@sha256:5de84243d1aa6a48ee7f3917d5c1ab80a1a59a0f8e4d13101d12bf97276961fc"}` | Container image for the console |
| console.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| console.image.repository | string | `"ghcr.io/stellwerk-labs/platform-orchestrator-frontend"` | Image repository. Prepend repository hostname and path as per your setup, e.g. `my-registry.example.com/orchestrator/platform-orchestrator-frontend` |
| console.image.tag | string | `"v1.8.0@sha256:5de84243d1aa6a48ee7f3917d5c1ab80a1a59a0f8e4d13101d12bf97276961fc"` | Image tag |
| console.nodeSelector | object | `{}` | Node selector constraints |
| console.podAnnotations | object | `{}` | Additional pod annotations |
| console.podLabels | object | `{}` | Additional pod labels |
| console.podSecurityContext | object | `{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context |
| console.replicaCount | int | `1` | Number of replicas |
| console.resources | object | `{}` | CPU/memory resource requests and limits |
| console.securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}` | Container-level security context |
| console.service | object | `{"port":9000,"type":"ClusterIP"}` | Service configuration |
| console.service.port | int | `9000` | Service port |
| console.service.type | string | `"ClusterIP"` | Service type |
| console.tolerations | list | `[]` | Pod tolerations |
| control-plane | object | `{"config":{"DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-controlplane","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","NATS_URL":"nats://platform-orchestrator-nats:4222","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","PROVIDER_RETIREMENT_ENABLED":"false","VAULT_AUTH":"kubernetes:platform-orchestrator-control-plane:platform-orchestrator","VAULT_ROLE":"orchestrator-control-plane"},"configurationProfiles":{"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_IDENTITY":"00000000-0000-7200-8000-000000000001"},"enabled":true,"requiredConfig":["DEPLOYMENT_ADMISSION_IDENTITY"]},"nativePluginEntitlements":{"config":{"PLUGIN_ENTITLEMENT_MODE":"production","PLUGIN_ENTITLEMENT_TRUST_FILE":"/etc/stellwerk/entitlements/trust.json"},"enabled":false,"secretFiles":[{"key":"trust.json","mountPath":"/etc/stellwerk/entitlements/trust.json","name":"native-plugin-entitlement-trust","secretName":""}]},"nativePluginGateway":{"config":{"PLUGIN_CA_FILE":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","PLUGIN_DATA_PLANE_INTERNAL_HTTP":"false","PLUGIN_DEVELOPMENT_HTTP":"false","PLUGIN_HOST_ENABLED":"true","PLUGIN_ISSUER":"stellwerk-control-plane","PLUGIN_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/plugins/signing-key.pem"},"enabled":false,"secretFiles":[{"key":"signing-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/signing-key.pem","name":"native-plugin-signing-key","secretName":""},{"key":"plugin-ca.pem","mountPath":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","name":"native-plugin-ca","secretName":""}]}},"env":[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"controlplane-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"controlplane-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}}],"image":{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-cp","tag":"v5.0.2@sha256:a1e23752ca3c3d10842b0502bb77085c278a44ba3711b96e94c50373dced97c0"},"serviceAccount":{"allowCreateToken":true},"strategy":{"type":"Recreate"}}` | --------------------------------------------------------------------------- The control plane manages organizations, projects, environments, modules, and runners. It is deployed as a backend-module subchart. |
| control-plane.affinity | object | `{}` | Pod affinity rules |
| control-plane.config | object | `{"DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-controlplane","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","NATS_URL":"nats://platform-orchestrator-nats:4222","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","PROVIDER_RETIREMENT_ENABLED":"false","VAULT_AUTH":"kubernetes:platform-orchestrator-control-plane:platform-orchestrator","VAULT_ROLE":"orchestrator-control-plane"}` | Configuration environment variables (injected via ConfigMap) |
| control-plane.config.DATABASE_HOST | string | `"platform-orchestrator-cnpg-databases"` | PostgreSQL host (should match the CNPG cluster service name) |
| control-plane.config.DATABASE_NAME | string | `"orchestrator-controlplane"` | PostgreSQL database name for the control plane |
| control-plane.config.DATABASE_PORT | string | `"5432"` | PostgreSQL port |
| control-plane.config.DATABASE_SSLMODE | string | `"disable"` | PostgreSQL TLS mode. Keep disable for compatibility; require encrypts without plaintext fallback; verify-full also verifies the server identity. |
| control-plane.config.NATS_URL | string | `"nats://platform-orchestrator-nats:4222"` | NATS endpoint used for durable service events |
| control-plane.config.OTEL_EXPORTER_OTLP_ENDPOINT | string | `"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317"` | OpenTelemetry collector endpoint |
| control-plane.config.PROVIDER_RETIREMENT_ENABLED | string | `"false"` | Enable deferred Provider deletion only after every CP/DP writer has been upgraded and its usage proof qualified. |
| control-plane.config.VAULT_AUTH | string | `"kubernetes:platform-orchestrator-control-plane:platform-orchestrator"` | Vault authentication string Format: "kubernetes:<service account name>:<audience1>,<audience2>" |
| control-plane.config.VAULT_ROLE | string | `"orchestrator-control-plane"` | Vault role for the control plane |
| control-plane.configurationProfiles | object | `{"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_IDENTITY":"00000000-0000-7200-8000-000000000001"},"enabled":true,"requiredConfig":["DEPLOYMENT_ADMISSION_IDENTITY"]},"nativePluginEntitlements":{"config":{"PLUGIN_ENTITLEMENT_MODE":"production","PLUGIN_ENTITLEMENT_TRUST_FILE":"/etc/stellwerk/entitlements/trust.json"},"enabled":false,"secretFiles":[{"key":"trust.json","mountPath":"/etc/stellwerk/entitlements/trust.json","name":"native-plugin-entitlement-trust","secretName":""}]},"nativePluginGateway":{"config":{"PLUGIN_CA_FILE":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","PLUGIN_DATA_PLANE_INTERNAL_HTTP":"false","PLUGIN_DEVELOPMENT_HTTP":"false","PLUGIN_HOST_ENABLED":"true","PLUGIN_ISSUER":"stellwerk-control-plane","PLUGIN_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/plugins/signing-key.pem"},"enabled":false,"secretFiles":[{"key":"signing-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/signing-key.pem","name":"native-plugin-signing-key","secretName":""},{"key":"plugin-ca.pem","mountPath":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","name":"native-plugin-ca","secretName":""}]}}` | Control Plane profiles. A profile contributes only while `enabled`; the plugin profiles stay off until an operator supplies their Secrets. |
| control-plane.configurationProfiles.deploymentAdmission | object | `{"config":{"DEPLOYMENT_ADMISSION_IDENTITY":"00000000-0000-7200-8000-000000000001"},"enabled":true,"requiredConfig":["DEPLOYMENT_ADMISSION_IDENTITY"]}` | Ordinary Deployment admission: Core guards each ordinary Deployment against concurrent Pin changes before the Data Plane commits it, and admits only the Data Plane's IAM platform principal named here. By default that is the admission principal IAM provisions under its fixed UUID (`iam.configurationProfiles.deploymentAdmission`). The one identity serves every organization, including organizations created later. To bring your own principal, set its UUID here and its token in `data-plane.configurationProfiles.deploymentAdmission`. |
| control-plane.configurationProfiles.nativePluginEntitlements | object | `{"config":{"PLUGIN_ENTITLEMENT_MODE":"production","PLUGIN_ENTITLEMENT_TRUST_FILE":"/etc/stellwerk/entitlements/trust.json"},"enabled":false,"secretFiles":[{"key":"trust.json","mountPath":"/etc/stellwerk/entitlements/trust.json","name":"native-plugin-entitlement-trust","secretName":""}]}` | Offline licence trust is consumed only by Core. This profile does not enable plugins or grant IAM rights. The issuer's private key is never mounted. Only the trust file is mounted: licence bundles are imported through the Plugin Manager API. Use a versioned Secret and restart Core when replacing trust. |
| control-plane.configurationProfiles.nativePluginGateway | object | `{"config":{"PLUGIN_CA_FILE":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","PLUGIN_DATA_PLANE_INTERNAL_HTTP":"false","PLUGIN_DEVELOPMENT_HTTP":"false","PLUGIN_HOST_ENABLED":"true","PLUGIN_ISSUER":"stellwerk-control-plane","PLUGIN_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/plugins/signing-key.pem"},"enabled":false,"secretFiles":[{"key":"signing-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/signing-key.pem","name":"native-plugin-signing-key","secretName":""},{"key":"plugin-ca.pem","mountPath":"/var/run/secrets/stellwerk/plugins/plugin-ca.pem","name":"native-plugin-ca","secretName":""}]}` | Native plugin gateway configuration. The signing key remains private to Core; plugin runtimes receive only its public key. |
| control-plane.env | list | `[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"controlplane-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"controlplane-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}}]` | Additional environment variables (injected directly into the pod spec) Typically used for secret references |
| control-plane.envFromSecrets | list | `[]` | Names of secrets to load as environment variables via envFrom |
| control-plane.image | object | `{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-cp","tag":"v5.0.2@sha256:a1e23752ca3c3d10842b0502bb77085c278a44ba3711b96e94c50373dced97c0"}` | Container image for the control plane |
| control-plane.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| control-plane.image.repository | string | `"ghcr.io/stellwerk-labs/platform-orchestrator-cp"` | Image repository. Prepend repository hostname and path as per your setup, e.g. `my-registry.example.com/orchestrator/platform-orchestrator-cp` |
| control-plane.image.tag | string | `"v5.0.2@sha256:a1e23752ca3c3d10842b0502bb77085c278a44ba3711b96e94c50373dced97c0"` | Image tag |
| control-plane.nodeSelector | object | `{}` | Node selector constraints |
| control-plane.otel | object | `{"enabled":false,"env":"production"}` | OpenTelemetry configuration |
| control-plane.otel.enabled | bool | `false` | Enable OpenTelemetry instrumentation |
| control-plane.otel.env | string | `"production"` | OTEL environment name (used in resource attributes) |
| control-plane.podAnnotations | object | `{}` | Additional pod annotations |
| control-plane.podLabels | object | `{}` | Additional pod labels |
| control-plane.podSecurityContext | object | `{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context |
| control-plane.replicaCount | int | `1` | Number of replicas |
| control-plane.resources | object | `{}` | CPU/memory resource requests and limits |
| control-plane.securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}` | Container-level security context |
| control-plane.service | object | `{"createHeadless":false,"port":8080,"type":"ClusterIP"}` | Service configuration |
| control-plane.service.createHeadless | bool | `false` | Select headless mode for this Service, keeping its name (required for data plane internal communication) |
| control-plane.service.port | int | `8080` | Service port |
| control-plane.service.type | string | `"ClusterIP"` | Service type |
| control-plane.serviceAccount | object | `{"allowCreateToken":true}` | Service account configuration |
| control-plane.serviceAccount.allowCreateToken | bool | `true` | Allow the service account to create tokens (needed for Vault auth) |
| control-plane.serviceAccount.annotations | object | `{}` | Annotations to add to the service account |
| control-plane.serviceAccount.create | bool | `true` | Create a dedicated service account |
| control-plane.serviceAccount.name | string | `""` | Override the service account name (defaults to fullname) |
| control-plane.startupProbe | object | `{"failureThreshold":60,"httpGet":{"path":"/alive","port":8080,"scheme":"HTTP"},"periodSeconds":5}` | Startup probe delaying liveness checks until dependencies and database migrations are ready. Adjust the budget for large upgrades; set to null to disable. |
| control-plane.strategy | object | `{"type":"Recreate"}` | Stop the old Control Plane before starting a new version so database migrations never run beside an older writer during upgrades. |
| control-plane.tolerations | list | `[]` | Pod tolerations |
| data-plane | object | `{"config":{"DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-dataplane","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","DEPLOYMENT_QUEUE_DEFAULT_TTL":"2h","DEPLOYMENT_QUEUE_MAX_DEPTH":"10","DEPLOYMENT_QUEUE_MAX_TTL":"24h","INTERNAL_DATAPLANE_HOSTNAME":"platform-orchestrator-data-plane.platform-orchestrator.svc.cluster.local","K8S_RUNNER_POD_SCHEDULING_DELAY":"30s","NATS_URL":"nats://platform-orchestrator-nats:4222","OIDC_ISSUER_URL":"","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","RUNNER_GATEWAY_INTERNAL_URL":"http://platform-orchestrator-runner-gateway.platform-orchestrator.svc:8080/runner-gateway","RUNNER_GATEWAY_URL":"https://api.platform-orchestrator.local/runner-gateway","RUNNER_IMAGE":"ghcr.io/stellwerk-labs/platform-orchestrator-runner:v3.4.1@sha256:39995d669098675e9bf3a9f2fdba68e15719ebe95b4b64baa1ca769847891791","VAULT_AUTH":"kubernetes:platform-orchestrator-data-plane:platform-orchestrator","VAULT_ROLE":"orchestrator-data-plane","VAULT_TRANSIT_MOUNT":"transit"},"configurationProfiles":{"coreTrust":{"config":{"SSL_CERT_DIR":"/etc/ssl/certs:/etc/stellwerk/core-ca"},"enabled":"{{ include \"platform-orchestrator.chartIssuesCoreCA\" . }}","secretFiles":[{"key":"ca.crt","mountPath":"/etc/stellwerk/core-ca/ca.crt","name":"core-ca","secretName":"{{ include \"platform-orchestrator.coreCASecret\" . }}"}]},"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL":"https://{{ .Values.global.gatewayApi.backend.hostname }}"},"enabled":true,"httpsOrigins":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"requiredConfig":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","name":"deployment-admission-core-token","secretName":"platform-orchestrator-secrets"}]},"nativeExternalDeployment":{"config":{"EXTERNAL_DEPLOYMENT_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/plugins/core-bearer-token","EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL":"","EXTERNAL_DEPLOYMENT_ENABLED":"true","EXTERNAL_DEPLOYMENT_ISSUER":"stellwerk-control-plane","EXTERNAL_DEPLOYMENT_VERIFICATION_KEY_FILE":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem"},"enabled":false,"httpsOrigins":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"requiredConfig":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"secretFiles":[{"key":"gateway-public-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem","name":"native-plugin-verification-key","secretName":""},{"key":"core-bearer-token","mountPath":"/var/run/secrets/stellwerk/plugins/core-bearer-token","name":"native-plugin-core-token","secretName":""}]},"pipelineSigning":{"config":{"PIPELINE_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/pipeline/signing-key.pem"},"enabled":true,"secretFiles":[{"key":"pipelineSigningKey","mountPath":"/var/run/secrets/stellwerk/pipeline/signing-key.pem","name":"pipeline-signing-key","secretName":"platform-orchestrator-secrets"}]}},"env":[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"dataplane-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"dataplane-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}},{"name":"RUNNER_TOKEN_SALT","valueFrom":{"secretKeyRef":{"key":"runnerTokenSalt","name":"platform-orchestrator-secrets"}}}],"image":{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-dp","tag":"v5.0.2@sha256:45e0b9b561912f81c886bc2c364ff36b393f2904a9c378784b428f85cf5589e9"},"service":{"createHeadless":true},"serviceAccount":{"allowCreateToken":true},"strategy":{"type":"Recreate"}}` | --------------------------------------------------------------------------- The data plane handles deployments, active resources and logs. It is deployed as a backend-module subchart. |
| data-plane.affinity | object | `{}` | Pod affinity rules |
| data-plane.config | object | `{"DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-dataplane","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","DEPLOYMENT_QUEUE_DEFAULT_TTL":"2h","DEPLOYMENT_QUEUE_MAX_DEPTH":"10","DEPLOYMENT_QUEUE_MAX_TTL":"24h","INTERNAL_DATAPLANE_HOSTNAME":"platform-orchestrator-data-plane.platform-orchestrator.svc.cluster.local","K8S_RUNNER_POD_SCHEDULING_DELAY":"30s","NATS_URL":"nats://platform-orchestrator-nats:4222","OIDC_ISSUER_URL":"","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","RUNNER_GATEWAY_INTERNAL_URL":"http://platform-orchestrator-runner-gateway.platform-orchestrator.svc:8080/runner-gateway","RUNNER_GATEWAY_URL":"https://api.platform-orchestrator.local/runner-gateway","RUNNER_IMAGE":"ghcr.io/stellwerk-labs/platform-orchestrator-runner:v3.4.1@sha256:39995d669098675e9bf3a9f2fdba68e15719ebe95b4b64baa1ca769847891791","VAULT_AUTH":"kubernetes:platform-orchestrator-data-plane:platform-orchestrator","VAULT_ROLE":"orchestrator-data-plane","VAULT_TRANSIT_MOUNT":"transit"}` | Configuration environment variables (injected via ConfigMap) |
| data-plane.config.DATABASE_HOST | string | `"platform-orchestrator-cnpg-databases"` | PostgreSQL host (should match the CNPG cluster service name) |
| data-plane.config.DATABASE_NAME | string | `"orchestrator-dataplane"` | PostgreSQL database name for the data plane |
| data-plane.config.DATABASE_PORT | string | `"5432"` | PostgreSQL port |
| data-plane.config.DATABASE_SSLMODE | string | `"disable"` | PostgreSQL TLS mode. Keep disable for compatibility; require encrypts without plaintext fallback; verify-full also verifies the server identity. |
| data-plane.config.DEPLOYMENT_QUEUE_DEFAULT_TTL | string | `"2h"` | How long a queued deploy or rollback waits before it expires, unless the request sets its own TTL |
| data-plane.config.DEPLOYMENT_QUEUE_MAX_DEPTH | string | `"10"` | Most deploy and rollback requests one Environment may hold in its deployment queue |
| data-plane.config.DEPLOYMENT_QUEUE_MAX_TTL | string | `"24h"` | Longest TTL a queued request may ask for |
| data-plane.config.INTERNAL_DATAPLANE_HOSTNAME | string | `"platform-orchestrator-data-plane.platform-orchestrator.svc.cluster.local"` | Internal data plane hostname (headless service FQDN) Format: <headless svc name>.<namespace>.svc.cluster.local |
| data-plane.config.K8S_RUNNER_POD_SCHEDULING_DELAY | string | `"30s"` | Scheduling delay for runner pods |
| data-plane.config.NATS_URL | string | `"nats://platform-orchestrator-nats:4222"` | NATS endpoint used for durable deployment and runner messages |
| data-plane.config.OIDC_ISSUER_URL | string | `""` | OIDC issuer URL for the built-in OIDC provider (leave empty to disable) |
| data-plane.config.OTEL_EXPORTER_OTLP_ENDPOINT | string | `"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317"` | OpenTelemetry collector endpoint |
| data-plane.config.RUNNER_GATEWAY_INTERNAL_URL | string | `"http://platform-orchestrator-runner-gateway.platform-orchestrator.svc:8080/runner-gateway"` | Namespace-qualified gateway for Kubernetes runner Jobs in any namespace of this cluster. Override for a different release name or Orchestrator namespace. |
| data-plane.config.RUNNER_GATEWAY_URL | string | `"https://api.platform-orchestrator.local/runner-gateway"` | Public HTTPS gateway used by runner Jobs outside this Kubernetes cluster. Keep the hostname aligned with global.gatewayApi.backend.hostname. |
| data-plane.config.RUNNER_IMAGE | string | `"ghcr.io/stellwerk-labs/platform-orchestrator-runner:v3.4.1@sha256:39995d669098675e9bf3a9f2fdba68e15719ebe95b4b64baa1ca769847891791"` | Runner image used for deployments. Prepend repository hostname and path as per your setup, e.g. `my-registry.example.com/orchestrator/platform-orchestrator-runner:vX.Y.Z` |
| data-plane.config.VAULT_AUTH | string | `"kubernetes:platform-orchestrator-data-plane:platform-orchestrator"` | Vault authentication string Format: "kubernetes:<service account name>:<audience1>,<audience2>" |
| data-plane.config.VAULT_ROLE | string | `"orchestrator-data-plane"` | Vault role for the data plane |
| data-plane.config.VAULT_TRANSIT_MOUNT | string | `"transit"` | Path of the Vault Transit engine, without outer slashes. Existing ciphertext stays bound to its engine |
| data-plane.configurationProfiles | object | `{"coreTrust":{"config":{"SSL_CERT_DIR":"/etc/ssl/certs:/etc/stellwerk/core-ca"},"enabled":"{{ include \"platform-orchestrator.chartIssuesCoreCA\" . }}","secretFiles":[{"key":"ca.crt","mountPath":"/etc/stellwerk/core-ca/ca.crt","name":"core-ca","secretName":"{{ include \"platform-orchestrator.coreCASecret\" . }}"}]},"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL":"https://{{ .Values.global.gatewayApi.backend.hostname }}"},"enabled":true,"httpsOrigins":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"requiredConfig":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","name":"deployment-admission-core-token","secretName":"platform-orchestrator-secrets"}]},"nativeExternalDeployment":{"config":{"EXTERNAL_DEPLOYMENT_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/plugins/core-bearer-token","EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL":"","EXTERNAL_DEPLOYMENT_ENABLED":"true","EXTERNAL_DEPLOYMENT_ISSUER":"stellwerk-control-plane","EXTERNAL_DEPLOYMENT_VERIFICATION_KEY_FILE":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem"},"enabled":false,"httpsOrigins":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"requiredConfig":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"secretFiles":[{"key":"gateway-public-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem","name":"native-plugin-verification-key","secretName":""},{"key":"core-bearer-token","mountPath":"/var/run/secrets/stellwerk/plugins/core-bearer-token","name":"native-plugin-core-token","secretName":""}]},"pipelineSigning":{"config":{"PIPELINE_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/pipeline/signing-key.pem"},"enabled":true,"secretFiles":[{"key":"pipelineSigningKey","mountPath":"/var/run/secrets/stellwerk/pipeline/signing-key.pem","name":"pipeline-signing-key","secretName":"platform-orchestrator-secrets"}]}}` | Optional Data Plane profiles. A profile contributes only while `enabled`. The admission endpoints are not public: the Data Plane reaches them through the authenticated HTTPS backend Gateway origin. |
| data-plane.configurationProfiles.coreTrust | object | `{"config":{"SSL_CERT_DIR":"/etc/ssl/certs:/etc/stellwerk/core-ca"},"enabled":"{{ include \"platform-orchestrator.chartIssuesCoreCA\" . }}","secretFiles":[{"key":"ca.crt","mountPath":"/etc/stellwerk/core-ca/ca.crt","name":"core-ca","secretName":"{{ include \"platform-orchestrator.coreCASecret\" . }}"}]}` | Trust the API certificate when an issuer that the chart creates (`selfSigned` or `ca`) signs it, so the Data Plane can call the API hostname over HTTPS. It mounts that CA, the `ca.crt` of the chart's CA Secret (or, for `ca`, of the API certificate Secret), as an extra certificate directory next to the image's own. Public ACME certificates and an operator's own issuer turn it off; set `enabled` to override. |
| data-plane.configurationProfiles.deploymentAdmission | object | `{"config":{"DEPLOYMENT_ADMISSION_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL":"https://{{ .Values.global.gatewayApi.backend.hostname }}"},"enabled":true,"httpsOrigins":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"requiredConfig":["DEPLOYMENT_ADMISSION_CORE_GATEWAY_URL"],"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/core-bearer-token","name":"deployment-admission-core-token","secretName":"platform-orchestrator-secrets"}]}` | Ordinary Deployment admission: the Data Plane asks Core to guard each ordinary Deployment before it commits it, with the token of the IAM platform principal that `control-plane.configurationProfiles.deploymentAdmission` names. By default it calls the API hostname, which the Data Plane must resolve and reach over HTTPS from inside the cluster, with the token the chart generates (`deploymentAdmissionToken`). The gateway turns the token into an identity only over HTTPS and with Envoy Gateway; without them, point the origin at an authenticating gateway. It needs the Control Plane profile. Disable all three admission profiles to turn admission off, which also turns off native agents. |
| data-plane.configurationProfiles.nativeExternalDeployment | object | `{"config":{"EXTERNAL_DEPLOYMENT_CORE_BEARER_TOKEN_FILE":"/var/run/secrets/stellwerk/plugins/core-bearer-token","EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL":"","EXTERNAL_DEPLOYMENT_ENABLED":"true","EXTERNAL_DEPLOYMENT_ISSUER":"stellwerk-control-plane","EXTERNAL_DEPLOYMENT_VERIFICATION_KEY_FILE":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem"},"enabled":false,"httpsOrigins":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"requiredConfig":["EXTERNAL_DEPLOYMENT_CORE_GATEWAY_URL"],"secretFiles":[{"key":"gateway-public-key.pem","mountPath":"/var/run/secrets/stellwerk/plugins/gateway-public-key.pem","name":"native-plugin-verification-key","secretName":""},{"key":"core-bearer-token","mountPath":"/var/run/secrets/stellwerk/plugins/core-bearer-token","name":"native-plugin-core-token","secretName":""}]}` | Native external-deployment admission for plugin dispatches, with the verifier key and the plugin admission checker's token. |
| data-plane.configurationProfiles.pipelineSigning | object | `{"config":{"PIPELINE_SIGNING_KEY_FILE":"/var/run/secrets/stellwerk/pipeline/signing-key.pem"},"enabled":true,"secretFiles":[{"key":"pipelineSigningKey","mountPath":"/var/run/secrets/stellwerk/pipeline/signing-key.pem","name":"pipeline-signing-key","secretName":"platform-orchestrator-secrets"}]}` | Sign the commands the Data Plane sends to native agents. The chart generates the Ed25519 key once, as a PKCS#8 PEM in `platform-orchestrator-secrets` (`pipelineSigningKey`), and keeps it on upgrades; each agent verifies with its public half (see the install notes). To bring your own key, point `secretFiles[0]` at your Secret. A new key needs every agent to switch to its public half at once. |
| data-plane.env | list | `[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"dataplane-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"dataplane-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}},{"name":"RUNNER_TOKEN_SALT","valueFrom":{"secretKeyRef":{"key":"runnerTokenSalt","name":"platform-orchestrator-secrets"}}}]` | Additional environment variables (injected directly into the pod spec) Typically used for secret references |
| data-plane.envFromSecrets | list | `[]` | Names of secrets to load as environment variables via envFrom |
| data-plane.image | object | `{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-dp","tag":"v5.0.2@sha256:45e0b9b561912f81c886bc2c364ff36b393f2904a9c378784b428f85cf5589e9"}` | Container image for the data plane |
| data-plane.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| data-plane.image.repository | string | `"ghcr.io/stellwerk-labs/platform-orchestrator-dp"` | Image repository. Prepend repository hostname and path as per your setup, e.g. `my-registry.example.com/orchestrator/platform-orchestrator-dp` |
| data-plane.image.tag | string | `"v5.0.2@sha256:45e0b9b561912f81c886bc2c364ff36b393f2904a9c378784b428f85cf5589e9"` | Image tag |
| data-plane.nodeSelector | object | `{}` | Node selector constraints |
| data-plane.otel | object | `{"enabled":false,"env":"production"}` | OpenTelemetry configuration |
| data-plane.otel.enabled | bool | `false` | Enable OpenTelemetry instrumentation |
| data-plane.otel.env | string | `"production"` | OTEL environment name (used in resource attributes) |
| data-plane.podAnnotations | object | `{}` | Additional pod annotations |
| data-plane.podLabels | object | `{}` | Additional pod labels |
| data-plane.podSecurityContext | object | `{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context |
| data-plane.replicaCount | int | `1` | Number of replicas |
| data-plane.resources | object | `{}` | CPU/memory resource requests and limits |
| data-plane.securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}` | Container-level security context |
| data-plane.service | object | `{"createHeadless":true}` | Service configuration |
| data-plane.service.createHeadless | bool | `true` | Select headless mode for the existing data plane Service (required for internal communication) |
| data-plane.service.port | int | `8080` | Service port |
| data-plane.service.type | string | `"ClusterIP"` | Service type |
| data-plane.serviceAccount | object | `{"allowCreateToken":true}` | Service account configuration |
| data-plane.serviceAccount.allowCreateToken | bool | `true` | Allow the service account to create tokens (needed for Vault auth) |
| data-plane.serviceAccount.annotations | object | `{}` | Annotations to add to the service account |
| data-plane.serviceAccount.create | bool | `true` | Create a dedicated service account |
| data-plane.serviceAccount.name | string | `""` | Override the service account name (defaults to fullname) |
| data-plane.startupProbe | object | `{"failureThreshold":60,"httpGet":{"path":"/alive","port":8080,"scheme":"HTTP"},"periodSeconds":5}` | Startup probe delaying liveness checks until dependencies and database migrations are ready. Adjust the budget for large upgrades; set to null to disable. |
| data-plane.strategy | object | `{"type":"Recreate"}` | Stop the old Data Plane before starting a new version so database migrations never run beside an older writer during upgrades. |
| data-plane.tolerations | list | `[]` | Pod tolerations |
| global.certificates | object | `{"createIssuer":true,"enabled":true,"issuer":{"acme":{"email":"","privateKeySecretRef":"letsencrypt-account-key","server":"https://acme-v02.api.letsencrypt.org/directory","solvers":[]},"ca":{"secretName":"ca-key-pair"},"type":"selfSigned"},"issuerRef":{"kind":"ClusterIssuer","name":"platform-orchestrator-issuer"}}` | ------------------------------------------------------------------------- |
| global.certificates.createIssuer | bool | `true` | Create a ClusterIssuer resource (set to false if one already exists) |
| global.certificates.enabled | bool | `true` | Enable automatic TLS certificate generation via cert-manager |
| global.certificates.issuer | object | `{"acme":{"email":"","privateKeySecretRef":"letsencrypt-account-key","server":"https://acme-v02.api.letsencrypt.org/directory","solvers":[]},"ca":{"secretName":"ca-key-pair"},"type":"selfSigned"}` | Issuer configuration (only used when createIssuer is true) |
| global.certificates.issuer.acme | object | `{"email":"","privateKeySecretRef":"letsencrypt-account-key","server":"https://acme-v02.api.letsencrypt.org/directory","solvers":[]}` | ACME issuer configuration (used when type is "acme") |
| global.certificates.issuer.acme.email | string | `""` | Email address for ACME registration |
| global.certificates.issuer.acme.privateKeySecretRef | string | `"letsencrypt-account-key"` | Name of the secret to store the ACME account private key |
| global.certificates.issuer.acme.server | string | `"https://acme-v02.api.letsencrypt.org/directory"` | ACME server URL |
| global.certificates.issuer.acme.solvers | list | `[]` | ACME challenge solvers. Configure a separate solver such as DNS-01 for the API hostname when using the default IAM external authentication. |
| global.certificates.issuer.ca | object | `{"secretName":"ca-key-pair"}` | CA issuer configuration (used when type is "ca") Requires a pre-existing secret with tls.crt and tls.key |
| global.certificates.issuer.ca.secretName | string | `"ca-key-pair"` | Name of the secret containing the CA certificate key pair |
| global.certificates.issuer.type | string | `"selfSigned"` | Issuer type: "selfSigned", "ca", or "acme". With "selfSigned" the self-signed issuer signs one CA, `<issuerRef.name>-ca` (10 years, its key never rotates), and that CA issues the gateway certificates. Trust the CA once: it is the `ca.crt` of its Secret and of every gateway certificate Secret. |
| global.certificates.issuerRef | object | `{"kind":"ClusterIssuer","name":"platform-orchestrator-issuer"}` | Reference to the cert-manager issuer to use for certificates |
| global.config | object | `{"CONTROL_PLANE_URL":"http://platform-orchestrator-control-plane:8080","DATA_PLANE_URL":"http://platform-orchestrator-data-plane:8080","IAM_URL":"http://platform-orchestrator-iam:8080","NATS_URL":"nats://platform-orchestrator-nats:4222","VAULT_AUTH_MOUNT":"kubernetes","VAULT_KV_MOUNT":"secret","VAULT_URL":"http://openbao.openbao:8200"}` | ------------------------------------------------------------------------- These are used for inter-service communication within the cluster. |
| global.config.CONTROL_PLANE_URL | string | `"http://platform-orchestrator-control-plane:8080"` | Internal URL of the control plane service |
| global.config.DATA_PLANE_URL | string | `"http://platform-orchestrator-data-plane:8080"` | Internal URL of the data plane service |
| global.config.IAM_URL | string | `"http://platform-orchestrator-iam:8080"` | Internal URL of the IAM service |
| global.config.NATS_URL | string | `"nats://platform-orchestrator-nats:4222"` | NATS endpoint shared by the control plane, data plane, and IAM service |
| global.config.VAULT_AUTH_MOUNT | string | `"kubernetes"` | Path of the Vault auth method (type kubernetes or jwt), without outer slashes |
| global.config.VAULT_KV_MOUNT | string | `"secret"` | Path of the Vault KV v2 engine, without outer slashes. Existing secrets are not moved |
| global.config.VAULT_URL | string | `"http://openbao.openbao:8200"` | Vault URL for secret management |
| global.enableAdminApi | bool | `true` | Enable the admin API (generates a superUserToken in the secrets) |
| global.gatewayApi | object | `{"backend":{"cors":{"allowCredentials":true,"allowHeaders":["DNT","Keep-Alive","User-Agent","X-Requested-With","X-Session-Activity","DecryptKey","If-Modified-Since","Cache-Control","Content-Type","Range","Authorization","Platform-Orchestrator-User-Agent","Idempotency-Key","If-Match"],"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"exposeHeaders":["Etag","Link"],"maxAge":"24h"},"extAuth":{"port":8080,"service":"platform-orchestrator-iam"},"hostname":"api.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"api-platform-orchestrator-cert"}]}},"className":"envoy-gateway","enabled":true,"frontend":{"cors":{"allowCredentials":true,"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"maxAge":"24h"},"hostname":"console.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"console-platform-orchestrator-cert"}]}},"keycloak":{"hostname":"keycloak.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"keycloak-platform-orchestrator-cert"}]}},"oidc":{},"useEnvoyGateway":true}` | ------------------------------------------------------------------------- Configures Kubernetes Gateway API resources (Gateways, HTTPRoutes, SecurityPolicies) for external access to the Platform Orchestrator. |
| global.gatewayApi.backend | object | `{"cors":{"allowCredentials":true,"allowHeaders":["DNT","Keep-Alive","User-Agent","X-Requested-With","X-Session-Activity","DecryptKey","If-Modified-Since","Cache-Control","Content-Type","Range","Authorization","Platform-Orchestrator-User-Agent","Idempotency-Key","If-Match"],"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"exposeHeaders":["Etag","Link"],"maxAge":"24h"},"extAuth":{"port":8080,"service":"platform-orchestrator-iam"},"hostname":"api.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"api-platform-orchestrator-cert"}]}}` | Backend (API) gateway configuration |
| global.gatewayApi.backend.cors | object | `{"allowCredentials":true,"allowHeaders":["DNT","Keep-Alive","User-Agent","X-Requested-With","X-Session-Activity","DecryptKey","If-Modified-Since","Cache-Control","Content-Type","Range","Authorization","Platform-Orchestrator-User-Agent","Idempotency-Key","If-Match"],"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"exposeHeaders":["Etag","Link"],"maxAge":"24h"}` | CORS configuration for the backend gateway |
| global.gatewayApi.backend.cors.allowCredentials | bool | `true` | Allow credentials (cookies, authorization headers) |
| global.gatewayApi.backend.cors.allowHeaders | list | `["DNT","Keep-Alive","User-Agent","X-Requested-With","X-Session-Activity","DecryptKey","If-Modified-Since","Cache-Control","Content-Type","Range","Authorization","Platform-Orchestrator-User-Agent","Idempotency-Key","If-Match"]` | Allowed request headers |
| global.gatewayApi.backend.cors.allowMethods | list | `["GET","POST","PUT","PATCH","DELETE","OPTIONS"]` | Allowed HTTP methods |
| global.gatewayApi.backend.cors.allowOrigins | list | `["https://*.platform-orchestrator.local"]` | Allowed origins. Envoy Gateway turns each `*` into the regex `.*` over the whole origin. No entry may match a `console.gatewayApi.route.pluginUiOrigins` entry: with plugin UIs, list the exact Console origins |
| global.gatewayApi.backend.cors.exposeHeaders | list | `["Etag","Link"]` | Headers exposed to the browser |
| global.gatewayApi.backend.cors.maxAge | string | `"24h"` | CORS preflight cache duration |
| global.gatewayApi.backend.extAuth | object | `{"port":8080,"service":"platform-orchestrator-iam"}` | External authentication configuration (Envoy Gateway only) |
| global.gatewayApi.backend.extAuth.port | int | `8080` | Service port for ext auth |
| global.gatewayApi.backend.extAuth.service | string | `"platform-orchestrator-iam"` | Service name for ext auth (IAM service) |
| global.gatewayApi.backend.hostname | string | `"api.platform-orchestrator.local"` | Hostname for the API gateway |
| global.gatewayApi.backend.http | bool | `true` | Enable HTTP listener (port 80). With `https` on, the default route redirects to HTTPS (308) |
| global.gatewayApi.backend.https | bool | `true` | Enable HTTPS listener (port 443) |
| global.gatewayApi.backend.tls | object | `{"certificateRefs":[{"kind":"Secret","name":"api-platform-orchestrator-cert"}]}` | TLS configuration for the HTTPS listener |
| global.gatewayApi.backend.tls.certificateRefs | list | `[{"kind":"Secret","name":"api-platform-orchestrator-cert"}]` | Certificate references for TLS termination |
| global.gatewayApi.className | string | `"envoy-gateway"` | GatewayClass name to use |
| global.gatewayApi.enabled | bool | `true` | Enable Gateway API resource creation |
| global.gatewayApi.frontend | object | `{"cors":{"allowCredentials":true,"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"maxAge":"24h"},"hostname":"console.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"console-platform-orchestrator-cert"}]}}` | Frontend (Console) gateway configuration |
| global.gatewayApi.frontend.cors | object | `{"allowCredentials":true,"allowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],"allowOrigins":["https://*.platform-orchestrator.local"],"maxAge":"24h"}` | CORS configuration for the frontend gateway |
| global.gatewayApi.frontend.hostname | string | `"console.platform-orchestrator.local"` | Hostname for the console gateway |
| global.gatewayApi.frontend.http | bool | `true` | Enable HTTP listener (port 80). With `https` on, the default route redirects to HTTPS (308) |
| global.gatewayApi.frontend.https | bool | `true` | Enable HTTPS listener (port 443) |
| global.gatewayApi.frontend.tls | object | `{"certificateRefs":[{"kind":"Secret","name":"console-platform-orchestrator-cert"}]}` | TLS configuration for the HTTPS listener |
| global.gatewayApi.frontend.tls.certificateRefs | list | `[{"kind":"Secret","name":"console-platform-orchestrator-cert"}]` | Certificate references for TLS termination |
| global.gatewayApi.keycloak | object | `{"hostname":"keycloak.platform-orchestrator.local","http":true,"https":true,"tls":{"certificateRefs":[{"kind":"Secret","name":"keycloak-platform-orchestrator-cert"}]}}` | Keycloak gateway configuration |
| global.gatewayApi.keycloak.hostname | string | `"keycloak.platform-orchestrator.local"` | Hostname for the Keycloak gateway |
| global.gatewayApi.keycloak.http | bool | `true` | Enable HTTP listener (port 80). With `https` on, the default route redirects to HTTPS (308) |
| global.gatewayApi.keycloak.https | bool | `true` | Enable HTTPS listener (port 443) |
| global.gatewayApi.keycloak.tls | object | `{"certificateRefs":[{"kind":"Secret","name":"keycloak-platform-orchestrator-cert"}]}` | TLS configuration for the HTTPS listener |
| global.gatewayApi.keycloak.tls.certificateRefs | list | `[{"kind":"Secret","name":"keycloak-platform-orchestrator-cert"}]` | Certificate references for TLS termination |
| global.gatewayApi.oidc | object | `{}` | OIDC provider gateway configuration (optional) If specified, exposes the built-in OIDC provider on a dedicated hostname. Set data-plane.config.OIDC_ISSUER_URL to the public URL of this gateway. |
| global.gatewayApi.useEnvoyGateway | bool | `true` | Enable Envoy Gateway-specific resources (SecurityPolicy for ext auth, CORS) |
| global.imagePullSecrets | list | `[]` | List of image pull secrets for private registries Example:   imagePullSecrets:     - name: my-registry-secret |
| global.keycloak | object | `{"database":{"host":"platform-orchestrator-cnpg-databases","name":"orchestrator-keycloak","owner":"keycloak_user","passwordSecretKey":"password","passwordSecretName":"keycloak-db-secret","port":"5432"},"realm":{"clientId":"platform-orchestrator","clientSecretName":"keycloak-client-secret","displayName":"Platform Orchestrator","name":"platform-orchestrator"}}` | ------------------------------------------------------------------------- |
| global.keycloak.database | object | `{"host":"platform-orchestrator-cnpg-databases","name":"orchestrator-keycloak","owner":"keycloak_user","passwordSecretKey":"password","passwordSecretName":"keycloak-db-secret","port":"5432"}` | Keycloak database configuration |
| global.keycloak.database.host | string | `"platform-orchestrator-cnpg-databases"` | PostgreSQL host for Keycloak |
| global.keycloak.database.name | string | `"orchestrator-keycloak"` | Database name for Keycloak |
| global.keycloak.database.owner | string | `"keycloak_user"` | Database owner/user for Keycloak |
| global.keycloak.database.passwordSecretKey | string | `"password"` | Key within the secret containing the password |
| global.keycloak.database.passwordSecretName | string | `"keycloak-db-secret"` | Secret name containing the Keycloak database password |
| global.keycloak.database.port | string | `"5432"` | PostgreSQL port for Keycloak |
| global.keycloak.realm | object | `{"clientId":"platform-orchestrator","clientSecretName":"keycloak-client-secret","displayName":"Platform Orchestrator","name":"platform-orchestrator"}` | Keycloak realm configuration |
| global.keycloak.realm.clientId | string | `"platform-orchestrator"` | OIDC client ID for the Platform Orchestrator |
| global.keycloak.realm.clientSecretName | string | `"keycloak-client-secret"` | Secret name containing the OIDC client secret |
| global.keycloak.realm.displayName | string | `"Platform Orchestrator"` | Realm display name shown in the UI |
| global.keycloak.realm.name | string | `"platform-orchestrator"` | Realm name |
| global.legacySpiceDB | object | `{"database":{"host":"platform-orchestrator-cnpg-databases","name":"orchestrator-spicedb","owner":"spicedb_user","passwordSecretKey":"password","passwordSecretName":"spicedb-db-secret","port":"5432"},"preserveDatabase":true}` | ------------------------------------------------------------------------- |
| global.legacySpiceDB.database.host | string | `"platform-orchestrator-cnpg-databases"` | Legacy SpiceDB PostgreSQL host |
| global.legacySpiceDB.database.name | string | `"orchestrator-spicedb"` | Legacy SpiceDB database name |
| global.legacySpiceDB.database.owner | string | `"spicedb_user"` | Legacy SpiceDB database owner |
| global.legacySpiceDB.database.passwordSecretKey | string | `"password"` | Password key in the legacy database secret |
| global.legacySpiceDB.database.passwordSecretName | string | `"spicedb-db-secret"` | Secret holding the legacy database password |
| global.legacySpiceDB.database.port | string | `"5432"` | Legacy SpiceDB PostgreSQL port |
| global.legacySpiceDB.preserveDatabase | bool | `true` | Preserve and manage the former SpiceDB database, owner, and credentials during the Casbin rollback window. Setting this to false leaves kept resources orphaned for explicit cleanup. |
| global.vaultMigration.acknowledgedMountChanges | object | `{}` | Exact static Vault mount changes acknowledged after entering the separate maintenance window. |
| iam | object | `{"config":{"ALLOWED_GOOGLE_CLIENT_IDS":"","ALLOWED_MICROSOFT_CLIENT_IDS":"","BROWSER_SESSION_IDLE_TIMEOUT":"15m","CLI_SESSION_TOKEN_TTL":"2h","DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-iam","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","KEYCLOAK_INTERNAL_URL":"http://platform-orchestrator-keycloak-service:8080","NATS_URL":"nats://platform-orchestrator-nats:4222","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","PLATFORM_SETTINGS_READERS":"","PLATFORM_SETTINGS_WRITERS":"","PLUGIN_MANAGER_READERS":"","PLUGIN_MANAGER_WRITERS":"","SESSION_POLICY_RESET_TO_DEFAULTS":"false","SSO_CALLBACK_URL_PATH":"/auth/sso/callback"},"configurationProfiles":{"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/token"},"enabled":true,"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/token","name":"deployment-admission-token","secretName":"platform-orchestrator-secrets"}]},"pluginWorkloadIdentity":{"config":{"PLUGIN_WORKLOAD_BINDING_WRITERS":"","PLUGIN_WORKLOAD_JWKS_CA_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/ca.crt","PLUGIN_WORKLOAD_JWKS_TOKEN_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/token","PLUGIN_WORKLOAD_JWKS_URL":"https://kubernetes.default.svc/openid/v1/jwks","PLUGIN_WORKLOAD_STATIC_TOKEN_ADAPTER":"","PLUGIN_WORKLOAD_TOKEN_ISSUER":"","PLUGIN_WORKLOAD_TOKEN_TTL":"15m"},"enabled":false,"requiredConfig":["PLUGIN_WORKLOAD_TOKEN_ISSUER"],"serviceAccountIssuerDiscovery":true},"pluginWorkloadStaticJWKS":{"config":{"PLUGIN_WORKLOAD_JWKS_FILE":"/etc/stellwerk/plugin-workload/jwks.json"},"enabled":false,"secretFiles":[{"key":"jwks.json","mountPath":"/etc/stellwerk/plugin-workload/jwks.json","name":"plugin-workload-jwks","secretName":""}]}},"env":[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"iam-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"iam-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}},{"name":"KEYCLOAK_CLIENT_SECRET","valueFrom":{"secretKeyRef":{"key":"clientSecret","name":"keycloak-client-secret"}}},{"name":"SSO_STATE_SECRET","valueFrom":{"secretKeyRef":{"key":"ssoStateSecret","name":"platform-orchestrator-secrets"}}},{"name":"SUPER_USER_TOKEN","valueFrom":{"secretKeyRef":{"key":"superUserToken","name":"platform-orchestrator-secrets"}}}],"image":{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-iam","tag":"v2.9.1@sha256:f3b084890cc7685441e18fe5954a8323082492ba6fa9342f6ef6a875c1209854"},"strategy":{"type":"Recreate"}}` | --------------------------------------------------------------------------- The IAM service handles authentication, authorization, SSO, user management, and role-based access control. It is deployed as a backend-module subchart. |
| iam.affinity | object | `{}` | Pod affinity rules |
| iam.config | object | `{"ALLOWED_GOOGLE_CLIENT_IDS":"","ALLOWED_MICROSOFT_CLIENT_IDS":"","BROWSER_SESSION_IDLE_TIMEOUT":"15m","CLI_SESSION_TOKEN_TTL":"2h","DATABASE_HOST":"platform-orchestrator-cnpg-databases","DATABASE_NAME":"orchestrator-iam","DATABASE_PORT":"5432","DATABASE_SSLMODE":"disable","KEYCLOAK_INTERNAL_URL":"http://platform-orchestrator-keycloak-service:8080","NATS_URL":"nats://platform-orchestrator-nats:4222","OTEL_EXPORTER_OTLP_ENDPOINT":"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317","PLATFORM_SETTINGS_READERS":"","PLATFORM_SETTINGS_WRITERS":"","PLUGIN_MANAGER_READERS":"","PLUGIN_MANAGER_WRITERS":"","SESSION_POLICY_RESET_TO_DEFAULTS":"false","SSO_CALLBACK_URL_PATH":"/auth/sso/callback"}` | Configuration environment variables (injected via ConfigMap) |
| iam.config.ALLOWED_GOOGLE_CLIENT_IDS | string | `""` | Comma-separated Google OAuth client IDs for social login (leave empty to disable) |
| iam.config.ALLOWED_MICROSOFT_CLIENT_IDS | string | `""` | Comma-separated Microsoft OAuth client IDs for social login (leave empty to disable) |
| iam.config.BROWSER_SESSION_IDLE_TIMEOUT | string | `"15m"` | Initial Console inactivity timeout. Persisted runtime policy takes precedence after bootstrap. |
| iam.config.CLI_SESSION_TOKEN_TTL | string | `"2h"` | Initial CLI user-token lifetime. Persisted runtime policy takes precedence; service and Runner tokens are unaffected. |
| iam.config.DATABASE_HOST | string | `"platform-orchestrator-cnpg-databases"` | PostgreSQL host (should match the CNPG cluster service name) |
| iam.config.DATABASE_NAME | string | `"orchestrator-iam"` | PostgreSQL database name for IAM |
| iam.config.DATABASE_PORT | string | `"5432"` | PostgreSQL port |
| iam.config.DATABASE_SSLMODE | string | `"disable"` | PostgreSQL TLS mode. Keep disable for compatibility; require encrypts without plaintext fallback; verify-full also verifies the server identity. |
| iam.config.KEYCLOAK_INTERNAL_URL | string | `"http://platform-orchestrator-keycloak-service:8080"` | Keycloak internal URL (in-cluster service URL) |
| iam.config.NATS_URL | string | `"nats://platform-orchestrator-nats:4222"` | NATS endpoint used for durable identity events |
| iam.config.OTEL_EXPORTER_OTLP_ENDPOINT | string | `"http://otel-agent-collector.opentelemetry.svc.cluster.local:4317"` | OpenTelemetry collector endpoint |
| iam.config.PLATFORM_SETTINGS_READERS | string | `""` | Human user UUIDs (comma-separated) allowed to read installation settings. Organization roles do not grant access. |
| iam.config.PLATFORM_SETTINGS_WRITERS | string | `""` | Human user UUIDs (comma-separated) allowed to change installation settings; writers also read. Each must be an existing IAM user. |
| iam.config.PLUGIN_MANAGER_READERS | string | `""` | Comma-separated user IDs (UUIDs) holding the platform permission `plugin_manager_read` (read the Plugin Manager API). Writers also read, so list read-only operators here. Only users qualify: a service user, the internal system identity or the nil UUID stops IAM from starting. Empty grants read to nobody beyond the writers. |
| iam.config.PLUGIN_MANAGER_WRITERS | string | `""` | Comma-separated user IDs (UUIDs) holding the platform permission `plugin_manager_write` (manage plugins through the Plugin Manager API), which includes read. Only users qualify, as for the readers. Empty means nobody can manage plugins. |
| iam.config.SESSION_POLICY_RESET_TO_DEFAULTS | string | `"false"` | Explicit recovery only: reset persisted session policy from environment defaults on IAM startup. Return to false after recovery. |
| iam.config.SSO_CALLBACK_URL_PATH | string | `"/auth/sso/callback"` | SSO callback URL path |
| iam.configurationProfiles | object | `{"deploymentAdmission":{"config":{"DEPLOYMENT_ADMISSION_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/token"},"enabled":true,"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/token","name":"deployment-admission-token","secretName":"platform-orchestrator-secrets"}]},"pluginWorkloadIdentity":{"config":{"PLUGIN_WORKLOAD_BINDING_WRITERS":"","PLUGIN_WORKLOAD_JWKS_CA_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/ca.crt","PLUGIN_WORKLOAD_JWKS_TOKEN_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/token","PLUGIN_WORKLOAD_JWKS_URL":"https://kubernetes.default.svc/openid/v1/jwks","PLUGIN_WORKLOAD_STATIC_TOKEN_ADAPTER":"","PLUGIN_WORKLOAD_TOKEN_ISSUER":"","PLUGIN_WORKLOAD_TOKEN_TTL":"15m"},"enabled":false,"requiredConfig":["PLUGIN_WORKLOAD_TOKEN_ISSUER"],"serviceAccountIssuerDiscovery":true},"pluginWorkloadStaticJWKS":{"config":{"PLUGIN_WORKLOAD_JWKS_FILE":"/etc/stellwerk/plugin-workload/jwks.json"},"enabled":false,"secretFiles":[{"key":"jwks.json","mountPath":"/etc/stellwerk/plugin-workload/jwks.json","name":"plugin-workload-jwks","secretName":""}]}}` | IAM profiles. The plugin workload identity profiles (contract level v1alpha) are disabled by default, which keeps the token exchange off and renders no RBAC. |
| iam.configurationProfiles.deploymentAdmission | object | `{"config":{"DEPLOYMENT_ADMISSION_TOKEN_FILE":"/var/run/secrets/stellwerk/deployment-admission/token"},"enabled":true,"podAnnotations":{"checksum/deployment-admission-token":"{{ include \"platform-orchestrator.deploymentAdmissionTokenChecksum\" . }}"},"secretFiles":[{"key":"deploymentAdmissionToken","mountPath":"/var/run/secrets/stellwerk/deployment-admission/token","name":"deployment-admission-token","secretName":"platform-orchestrator-secrets"}]}` | Provision the Data Plane's admission principal: at start IAM creates or updates the platform principal with the fixed UUID that `control-plane.configurationProfiles.deploymentAdmission` names, with the static token in this file. The chart generates the token once (`deploymentAdmissionToken`, `SU-` and 64 base64url characters) and keeps it. IAM and the Data Plane read it only at start: after writing a new token into the Secret, `helm upgrade` restarts both. Needs an IAM image with the admission bootstrap. Disable it when you bring your own principal. |
| iam.configurationProfiles.pluginWorkloadIdentity | object | `{"config":{"PLUGIN_WORKLOAD_BINDING_WRITERS":"","PLUGIN_WORKLOAD_JWKS_CA_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/ca.crt","PLUGIN_WORKLOAD_JWKS_TOKEN_FILE":"/var/run/secrets/kubernetes.io/serviceaccount/token","PLUGIN_WORKLOAD_JWKS_URL":"https://kubernetes.default.svc/openid/v1/jwks","PLUGIN_WORKLOAD_STATIC_TOKEN_ADAPTER":"","PLUGIN_WORKLOAD_TOKEN_ISSUER":"","PLUGIN_WORKLOAD_TOKEN_TTL":"15m"},"enabled":false,"requiredConfig":["PLUGIN_WORKLOAD_TOKEN_ISSUER"],"serviceAccountIssuerDiscovery":true}` | Exchange projected Kubernetes ServiceAccount tokens of plugin workloads for short-lived IAM tokens. Enabling it requires `PLUGIN_WORKLOAD_TOKEN_ISSUER` and an IAM image with the exchange. IAM then reads the in-cluster JWKS with its own ServiceAccount token and cluster CA; `serviceAccountIssuerDiscovery` mounts that token and binds only the read-only ClusterRole `system:service-account-issuer-discovery`. Set it to false when `pluginWorkloadStaticJWKS` supplies the keys. |
| iam.configurationProfiles.pluginWorkloadIdentity.config.PLUGIN_WORKLOAD_BINDING_WRITERS | string | `""` | Comma-separated IAM principal UUIDs holding the platform-level permission `plugin_workload_binding_write` (the installation controller) |
| iam.configurationProfiles.pluginWorkloadIdentity.config.PLUGIN_WORKLOAD_STATIC_TOKEN_ADAPTER | string | `""` | Transitional adapter keeping static tokens of bound service users usable. Empty disables it; the only accepted version is `v1alpha`. |
| iam.configurationProfiles.pluginWorkloadIdentity.config.PLUGIN_WORKLOAD_TOKEN_ISSUER | string | `""` | The cluster's ServiceAccount token issuer (`--service-account-issuer`), for example `https://kubernetes.default.svc.cluster.local` |
| iam.configurationProfiles.pluginWorkloadIdentity.config.PLUGIN_WORKLOAD_TOKEN_TTL | string | `"15m"` | Lifetime of issued plugin workload tokens, 1m to 15m. Never empty: an empty value overrides the IAM default and fails startup. |
| iam.configurationProfiles.pluginWorkloadStaticJWKS | object | `{"config":{"PLUGIN_WORKLOAD_JWKS_FILE":"/etc/stellwerk/plugin-workload/jwks.json"},"enabled":false,"secretFiles":[{"key":"jwks.json","mountPath":"/etc/stellwerk/plugin-workload/jwks.json","name":"plugin-workload-jwks","secretName":""}]}` | Operator-supplied JWKS for clusters where IAM cannot reach the API server. Mounted read-only from a Secret; roll IAM after replacing it. |
| iam.env | list | `[{"name":"DATABASE_PASSWORD","valueFrom":{"secretKeyRef":{"key":"password","name":"iam-db-secret"}}},{"name":"DATABASE_USER","valueFrom":{"secretKeyRef":{"key":"username","name":"iam-db-secret"}}},{"name":"NATS_TOKEN","valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}},{"name":"KEYCLOAK_CLIENT_SECRET","valueFrom":{"secretKeyRef":{"key":"clientSecret","name":"keycloak-client-secret"}}},{"name":"SSO_STATE_SECRET","valueFrom":{"secretKeyRef":{"key":"ssoStateSecret","name":"platform-orchestrator-secrets"}}},{"name":"SUPER_USER_TOKEN","valueFrom":{"secretKeyRef":{"key":"superUserToken","name":"platform-orchestrator-secrets"}}}]` | Additional environment variables (injected directly into the pod spec) Typically used for secret references |
| iam.envFromSecrets | list | `[]` | Names of secrets to load as environment variables via envFrom |
| iam.image | object | `{"repository":"ghcr.io/stellwerk-labs/platform-orchestrator-iam","tag":"v2.9.1@sha256:f3b084890cc7685441e18fe5954a8323082492ba6fa9342f6ef6a875c1209854"}` | Container image for IAM |
| iam.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| iam.image.repository | string | `"ghcr.io/stellwerk-labs/platform-orchestrator-iam"` | Image repository. Prepend repository hostname and path as per your setup, e.g. `my-registry.example.com/orchestrator/platform-orchestrator-iam` |
| iam.image.tag | string | `"v2.9.1@sha256:f3b084890cc7685441e18fe5954a8323082492ba6fa9342f6ef6a875c1209854"` | Image tag |
| iam.nodeSelector | object | `{}` | Node selector constraints |
| iam.otel | object | `{"enabled":false,"env":"production"}` | OpenTelemetry configuration |
| iam.otel.enabled | bool | `false` | Enable OpenTelemetry instrumentation |
| iam.otel.env | string | `"production"` | OTEL environment name (used in resource attributes) |
| iam.podAnnotations | object | `{}` | Additional pod annotations |
| iam.podLabels | object | `{}` | Additional pod labels |
| iam.podSecurityContext | object | `{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context |
| iam.replicaCount | int | `1` | Number of replicas |
| iam.resources | object | `{}` | CPU/memory resource requests and limits |
| iam.securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}` | Container-level security context |
| iam.service | object | `{"createHeadless":false,"port":8080,"type":"ClusterIP"}` | Service configuration |
| iam.service.createHeadless | bool | `false` | Select headless mode for this Service, keeping its name (required for data plane internal communication) |
| iam.service.port | int | `8080` | Service port |
| iam.service.type | string | `"ClusterIP"` | Service type |
| iam.serviceAccount | object | `{"allowCreateToken":false,"annotations":{},"create":true,"name":""}` | Service account configuration |
| iam.serviceAccount.allowCreateToken | bool | `false` | Allow the service account to create tokens (needed for Vault auth) |
| iam.serviceAccount.annotations | object | `{}` | Annotations to add to the service account |
| iam.serviceAccount.create | bool | `true` | Create a dedicated service account |
| iam.serviceAccount.name | string | `""` | Override the service account name (defaults to fullname) |
| iam.startupProbe | object | `{"failureThreshold":60,"httpGet":{"path":"/alive","port":8080,"scheme":"HTTP"},"periodSeconds":5}` | Startup probe delaying liveness checks until dependencies and database migrations are ready. Adjust the budget for large upgrades; set to null to disable. |
| iam.strategy | object | `{"type":"Recreate"}` | Replace all IAM pods before starting the new version. This prevents old SpiceDB and new Casbin binaries from sharing the database during upgrades. |
| iam.tolerations | list | `[]` | Pod tolerations |
| keycloak | object | `{"enabled":true}` | Keycloak subchart (identity provider) |
| keycloak.bootstrapAdmin | object | `{"secretName":"keycloak-bootstrap-admin"}` | Bootstrap admin credentials |
| keycloak.bootstrapAdmin.secretName | string | `"keycloak-bootstrap-admin"` | Secret name containing the initial admin username and password |
| keycloak.enabled | bool | `true` | Enable the in-cluster Keycloak |
| keycloak.hostname | object | `{"admin":"","hostname":""}` | Hostname configuration |
| keycloak.hostname.admin | string | `""` | Admin console hostname (defaults to the public hostname) |
| keycloak.hostname.hostname | string | `""` | Public hostname for Keycloak (auto-derived from gateway config if empty) |
| keycloak.image | object | `{"repository":"quay.io/keycloak/keycloak","tag":"26.8.4@sha256:787cf57bff6f1b363a17e15bb87e08b9807159c67c22dc643cf794b740157504"}` | Container image configuration |
| keycloak.image.repository | string | `"quay.io/keycloak/keycloak"` | Image repository |
| keycloak.image.tag | string | `"26.8.4@sha256:787cf57bff6f1b363a17e15bb87e08b9807159c67c22dc643cf794b740157504"` | Image tag |
| keycloak.instances | int | `1` | Number of Keycloak instances |
| keycloak.resources | object | `{}` | CPU/memory resource requests and limits |
| messagingBootstrap.enabled | bool | `true` | Provision immutable JetStream streams and the encrypted runner-log object bucket. |
| messagingBootstrap.image | string | `""` | Defaults to the Runner Gateway image. Override with a Runner image that supports platform-nats-bootstrap. |
| messagingBootstrap.maxBytes.deadLetters | string | `"536870912"` |  |
| messagingBootstrap.maxBytes.events | string | `"1073741824"` |  |
| messagingBootstrap.maxBytes.runnerBundles | string | `"3221225472"` |  |
| messagingBootstrap.maxBytes.runnerCommands | string | `"536870912"` |  |
| messagingBootstrap.maxBytes.runnerEvents | string | `"1073741824"` |  |
| messagingBootstrap.maxBytes.runnerLogs | string | `"2147483648"` |  |
| messagingBootstrap.replicas | int | `1` |  |
| nats | object | `{"config":{"jetstream":{"enabled":true,"fileStore":{"enabled":true,"pvc":{"enabled":true,"size":"10Gi"}}},"merge":{"authorization":{"token":"<< $NATS_AUTH_TOKEN >>"}}},"container":{"env":{"NATS_AUTH_TOKEN":{"valueFrom":{"secretKeyRef":{"key":"natsAuthToken","name":"platform-orchestrator-secrets"}}}},"image":{"digest":"sha256:0991889c3f87631b510ecdf0cd0a93cc119bd4107c07f992419a1bd9349c6f7f","repository":"nats","tag":"2.15.4-scratch"},"resources":{"limits":{"cpu":"1","memory":"1Gi"},"requests":{"cpu":"100m","memory":"256Mi"}}},"enabled":true,"natsBox":{"enabled":false},"podTemplate":{"configChecksumAnnotation":true},"reloader":{"enabled":false}}` | Official NATS subchart. Disable it when using an external NATS service. |
| nats.container.image.repository | string | `"nats"` | Official NATS server image with only the server binary and default configuration. |
| runnerGateway | object | `{"enabled":true,"image":{"pullPolicy":"IfNotPresent","repository":"ghcr.io/stellwerk-labs/platform-orchestrator-runner","tag":"v3.4.1@sha256:39995d669098675e9bf3a9f2fdba68e15719ebe95b4b64baa1ca769847891791"},"replicaCount":2,"resources":{"limits":{"cpu":"500m","memory":"256Mi"},"requests":{"cpu":"50m","memory":"64Mi"}},"service":{"port":8080}}` | --------------------------------------------------------------------------- The gateway is the only runner-facing component. It translates the public HTTPS protocol into the internal JetStream streams and object stores. |


## Environment Variables from Secrets

Each backend service and the console can have secrets injected as environment
variables via `env` (individual `secretKeyRef` entries) or `envFromSecrets`
(entire secrets mounted as env vars). Both are fully overridable in your values
file. The tables below document the **default** configuration.

### Control Plane (`control-plane.env`)

| Env Var | Default Secret Name | Secret Key | Description |
|---------|---------------------|------------|-------------|
| `DATABASE_USER` | `controlplane-db-secret` | `username` | PostgreSQL username |
| `DATABASE_PASSWORD` | `controlplane-db-secret` | `password` | PostgreSQL password |
| `NATS_TOKEN` | `platform-orchestrator-secrets` | `natsAuthToken` | NATS authentication token |

### Data Plane (`data-plane.env`)

| Env Var | Default Secret Name | Secret Key | Description |
|---------|---------------------|------------|-------------|
| `DATABASE_USER` | `dataplane-db-secret` | `username` | PostgreSQL username |
| `DATABASE_PASSWORD` | `dataplane-db-secret` | `password` | PostgreSQL password |
| `NATS_TOKEN` | `platform-orchestrator-secrets` | `natsAuthToken` | NATS authentication token |
| `RUNNER_TOKEN_SALT` | `platform-orchestrator-secrets` | `runnerTokenSalt` | Salt for runner authentication tokens |

### IAM (`iam.env`)

| Env Var | Default Secret Name | Secret Key | Description |
|---------|---------------------|------------|-------------|
| `DATABASE_USER` | `iam-db-secret` | `username` | PostgreSQL username |
| `DATABASE_PASSWORD` | `iam-db-secret` | `password` | PostgreSQL password |
| `NATS_TOKEN` | `platform-orchestrator-secrets` | `natsAuthToken` | NATS authentication token |
| `KEYCLOAK_CLIENT_SECRET` | `keycloak-client-secret` | `clientSecret` | Keycloak OIDC client secret |
| `SENDGRID_API_KEY` | | | SendGrid API key to enable email invitations (disabled by default) |
| `SSO_STATE_SECRET` | `platform-orchestrator-secrets` | `ssoStateSecret` | Secret for SSO state parameter signing |
| `SUPER_USER_TOKEN` | `platform-orchestrator-secrets` | `superUserToken` | Admin API authentication token |
| `WORKOS_API_KEY` | | | WorkOS API key to enable SSO (disabled by default) |
| `WORKOS_CLIENT_ID` | | | WorkOS client ID to enable SSO (disabled by default) |

### Console

The console does not inject secrets via `env` by default. Use `console.envFromSecrets`
to mount additional secrets as environment variables if needed.

## Secrets

All secrets are **auto-generated** by the chart (or its subcharts) on first install and preserved across upgrades through Helm's `lookup`. No pre-existing secrets are required with `helm install` and `helm upgrade`; renderers without `lookup` regenerate them on every render (see [Native agents and Deployment admission](#native-agents-and-deployment-admission)). Never delete `platform-orchestrator-secrets`: the next upgrade generates every value in it anew, pods pick the new values up only as they restart, and until all of them have restarted and every agent has the new verification key, NATS connections, Runner tokens issued before, gateway receipts, agent commands and Deployment admission fail.

| Secret Name | Keys | Created By | Used By |
|-------------|------|------------|---------|
| `postgres-admin-secret` | `username`, `password` | cnpg-databases | CNPG cluster admin |
| `controlplane-db-secret` | `username`, `password` | cnpg-databases | Control Plane |
| `dataplane-db-secret` | `username`, `password` | cnpg-databases | Data Plane |
| `iam-db-secret` | `username`, `password` | cnpg-databases | IAM |
| `keycloak-db-secret` | `username`, `password` | cnpg-databases | Keycloak |
| `keycloak-bootstrap-admin` | `username`, `password` | keycloak | Keycloak |
| `keycloak-client-secret` | `clientSecret` | keycloak | Keycloak, IAM |
| `platform-orchestrator-secrets` | `natsAuthToken`, `runnerTokenSalt`, `runnerGatewayReceiptKey`, `pipelineSigningKey`, `deploymentAdmissionToken`, `deploymentAdmissionTokenGenerated`, `ssoStateSecret`, `superUserToken` | parent chart | Internal messaging, runner gateway, Control Plane, Data Plane, IAM |

## Database transport security

The Core database connections support configurable PostgreSQL TLS. See [Database TLS](../../docs/database-tls.md) for `require`, certificate verification and existing Secret-file mounts. The default remains `disable` for compatibility.
