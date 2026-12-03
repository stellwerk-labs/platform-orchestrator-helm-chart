{{- define "platform-orchestrator.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "platform-orchestrator.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "platform-orchestrator.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "platform-orchestrator.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "platform-orchestrator.selectorLabels" -}}
app.kubernetes.io/name: {{ include "platform-orchestrator.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Whether the chart runs its own CA for self-signed installations: the chart's
self-signed ClusterIssuer signs one long-lived CA, and that CA issues the
certificates of the gateways. Renders "true" or nothing.
*/}}
{{- define "platform-orchestrator.chartCA" -}}
{{- $certificates := .Values.global.certificates -}}
{{- if and .Values.global.gatewayApi.enabled $certificates.enabled $certificates.createIssuer (eq $certificates.issuer.type "selfSigned") }}true{{ end -}}
{{- end -}}

{{/*
The name of the chart's CA: its Certificate, Secret and Issuer. It derives from
global values only, so a subchart's configuration profile can name it too.
*/}}
{{- define "platform-orchestrator.chartCAName" -}}
{{- printf "%s-ca" .Values.global.certificates.issuerRef.name -}}
{{- end -}}

{{/*
The issuer of the gateways' certificates: the chart's CA, or the configured issuer.
*/}}
{{- define "platform-orchestrator.certificateIssuerRef" -}}
{{- if include "platform-orchestrator.chartCA" . -}}
kind: Issuer
name: {{ include "platform-orchestrator.chartCAName" . }}
{{- else -}}
{{- toYaml .Values.global.certificates.issuerRef -}}
{{- end -}}
{{- end -}}

{{/*
Whether an issuer that the chart creates (selfSigned through the chart's CA,
or ca) signs the API certificate. Renders "true" or nothing; it reads only
global values, so a subchart's configuration profile can use it.
*/}}
{{- define "platform-orchestrator.chartIssuesCoreCA" -}}
{{- $certificates := .Values.global.certificates -}}
{{- $backend := .Values.global.gatewayApi.backend -}}
{{- $caIssuer := and .Values.global.gatewayApi.enabled $certificates.enabled $certificates.createIssuer (eq $certificates.issuer.type "ca") -}}
{{- if and (or (include "platform-orchestrator.chartCA" .) $caIssuer) $backend.https $backend.tls }}true{{ end -}}
{{- end -}}

{{/*
The Secret whose `ca.crt` is the CA of the API certificate: the chart's CA
itself, which exists before it issues anything, or else the API certificate's
Secret. Reads only global values.
*/}}
{{- define "platform-orchestrator.coreCASecret" -}}
{{- if include "platform-orchestrator.chartCA" . -}}
{{- include "platform-orchestrator.chartCAName" . -}}
{{- else -}}
{{- (index .Values.global.gatewayApi.backend.tls.certificateRefs 0).name -}}
{{- end -}}
{{- end -}}

{{/*
The Deployment admission token's checksum, a pod annotation of IAM and the
Data Plane. Both read the token only at start, so a `helm upgrade` after the
token in platform-orchestrator-secrets changed restarts both together. It is
"generated" before the Secret exists and while the Secret holds the token the
chart generated, so installing, and upgrading without a new token, restart
nothing. It reads only release-wide data, so a subchart's configuration
profile can use it.
*/}}
{{- define "platform-orchestrator.deploymentAdmissionTokenChecksum" -}}
{{- include "platform-orchestrator.admissionTokenChecksumOf" ((lookup "v1" "Secret" .Release.Namespace "platform-orchestrator-secrets").data | default dict) -}}
{{- end -}}

{{/*
The checksum for the data of platform-orchestrator-secrets (base64 values).
*/}}
{{- define "platform-orchestrator.admissionTokenChecksumOf" -}}
{{- $token := get . "deploymentAdmissionToken" | default "" | b64dec -}}
{{- if or (not $token) (eq (sha256sum $token) (get . "deploymentAdmissionTokenGenerated" | default "" | b64dec)) -}}
generated
{{- else -}}
{{- sha256sum $token -}}
{{- end -}}
{{- end -}}

{{/*
One rule of an HTTPRoute to a Core backend or the runner gateway. Every rule
applies header hygiene: after its own filters it removes the request header
Po-Org-Id, which no product component sends, on every listener it serves.
Usage: include "platform-orchestrator.routeRule" (dict "matches" <list> "service" <name> "port" <port>
       ["filters" <list>] ["timeouts" <dict>])
*/}}
{{- define "platform-orchestrator.routeRule" -}}
- matches:
    {{- toYaml .matches | nindent 4 }}
  backendRefs:
    - name: {{ .service }}
      port: {{ .port }}
  {{- with .timeouts }}
  timeouts:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  filters:
    {{- with .filters }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
    - type: RequestHeaderModifier
      requestHeaderModifier:
        remove:
          - Po-Org-Id
{{- end -}}

{{/*
The parent of a route on one of the chart's Gateways. With TLS on (the
Gateway's `https` flag), the API, the Console, OIDC discovery and Keycloak are
served over HTTPS only: routes attach to the `https` listener, and the `http`
listener only redirects (platform-orchestrator.httpsRedirect).
Usage: include "platform-orchestrator.parentRef" (dict "name" <Gateway name> "gateway" <global.gatewayApi.<gateway>>)
*/}}
{{- define "platform-orchestrator.parentRef" -}}
- name: {{ .name }}
  {{- if .gateway.https }}
  sectionName: https
  {{- end }}
{{- end -}}

{{/*
With both listeners on, the one route of a Gateway's `http` listener: a 308
redirect to https that keeps the host, path, query and method. Routes with an
exact path, such as cert-manager's HTTP-01 solver routes, still win over it.
On a Gateway whose own policy authenticates (the API's ext-auth), a policy on
the route replaces it, so every request is redirected before any credential
check, as on the other Gateways.
Usage: include "platform-orchestrator.httpsRedirect" (dict "root" $ "name" <Gateway name> "gateway" <global.gatewayApi.<gateway>>)
*/}}
{{- define "platform-orchestrator.httpsRedirect" -}}
{{- if and .gateway.http .gateway.https }}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ .name }}-redirect
  labels:
    {{- include "platform-orchestrator.labels" .root | nindent 4 }}
spec:
  parentRefs:
    - name: {{ .name }}
      sectionName: http
  hostnames:
    - {{ .gateway.hostname | quote }}
  rules:
    - filters:
        - type: RequestRedirect
          requestRedirect:
            scheme: https
            statusCode: 308
{{- if and .root.Values.global.gatewayApi.useEnvoyGateway .gateway.extAuth }}
---
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: SecurityPolicy
metadata:
  name: {{ .name }}-redirect
  labels:
    {{- include "platform-orchestrator.labels" .root | nindent 4 }}
spec:
  targetRef:
    group: gateway.networking.k8s.io
    kind: HTTPRoute
    name: {{ .name }}-redirect
  authorization:
    defaultAction: Allow
{{- end }}
{{- end }}
{{- end -}}
