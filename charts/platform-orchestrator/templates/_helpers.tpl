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
The issuer of the gateways' certificates: the chart's CA, or the configured issuer.
*/}}
{{- define "platform-orchestrator.certificateIssuerRef" -}}
{{- if include "platform-orchestrator.chartCA" . -}}
kind: Issuer
name: {{ include "platform-orchestrator.fullname" . }}-ca
{{- else -}}
{{- toYaml .Values.global.certificates.issuerRef -}}
{{- end -}}
{{- end -}}
