# backend-module

A Helm chart for deploying Platform Orchestrator backend module

`service.createHeadless` selects headless mode for the single Service at the
existing name (`type: ClusterIP`, `clusterIP: None`). It does not create an
additional Service. When false, `service.type` applies normally. Changing mode
on an existing Service requires an explicit operator-managed migration because
Kubernetes does not allow its primary `clusterIP` to change in place. The chart
does not delete or recreate Services automatically.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Pod affinity rules |
| config | object | `{}` | Environment variables included in the ConfigMap |
| configurationProfiles | object | `{}` | Disabled-by-default groups of ConfigMap values and operator-owned Secret file mounts. A profile contributes nothing until `enabled` is true. Every enabled Secret file requires a non-empty Secret name, key, and absolute mount path; Helm rendering fails closed when any reference is incomplete. An enabled profile with `serviceAccountIssuerDiscovery: true` mounts the pod's ServiceAccount token and binds the ServiceAccount to the read-only ClusterRole `system:service-account-issuer-discovery`. `enabled`, each `config` value and each `secretName` may be a template, rendered with tpl in this backend's scope (for example `"https://{{ .Values.global.gatewayApi.backend.hostname }}"`); a templated `enabled` must render to `true` or `false`, and the checks apply to the rendered values. `podAnnotations` of an enabled profile, also rendered with tpl, annotate the pod, for example to restart it when a Secret changes; rendering fails when two of them, or `podAnnotations`, set the same key. |
| env | list | `[]` | Additional environment variables (typically secret references) |
| envFromSecrets | list | `[]` | Names of secrets to load as environment variables via envFrom |
| image | object | `{"pullPolicy":"IfNotPresent","repository":"docker.io/library/busybox","tag":"latest"}` | Container image configuration |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| image.repository | string | `"docker.io/library/busybox"` | Image repository |
| image.tag | string | `"latest"` | Image tag |
| nodeSelector | object | `{}` | Node selector constraints |
| otel | object | `{"enabled":false,"env":"production"}` | OpenTelemetry configuration |
| otel.enabled | bool | `false` | Enable OpenTelemetry instrumentation |
| otel.env | string | `"production"` | OTEL environment name (used in resource attributes) |
| podAnnotations | object | `{}` | Additional pod annotations |
| podLabels | object | `{}` | Additional pod labels |
| podSecurityContext | object | `{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context |
| replicaCount | int | `1` | Number of replicas |
| resources | object | `{}` | CPU/memory resource requests and limits |
| securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}` | Container-level security context |
| service | object | `{"createHeadless":false,"port":8080,"type":"ClusterIP"}` | Service configuration |
| service.createHeadless | bool | `false` | Select headless mode for this Service, keeping its name (required for data plane internal communication) |
| service.port | int | `8080` | Service port |
| service.type | string | `"ClusterIP"` | Service type |
| serviceAccount | object | `{"allowCreateToken":false,"annotations":{},"create":true,"name":""}` | Service account configuration |
| serviceAccount.allowCreateToken | bool | `false` | Allow the service account to create tokens (needed for Vault auth) |
| serviceAccount.annotations | object | `{}` | Annotations to add to the service account |
| serviceAccount.create | bool | `true` | Create a dedicated service account |
| serviceAccount.name | string | `""` | Override the service account name (defaults to fullname) |
| startupProbe | object | `{"failureThreshold":60,"httpGet":{"path":"/alive","port":8080,"scheme":"HTTP"},"periodSeconds":5}` | Startup probe delaying liveness checks until dependencies and database migrations are ready. Adjust the budget for large upgrades; set to null to disable. |
| strategy | object | `{}` | Deployment update strategy |
| tolerations | list | `[]` | Pod tolerations |
