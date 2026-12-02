{{- define "backend-module.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "backend-module.fullname" -}}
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

{{- define "backend-module.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "backend-module.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "backend-module.selectorLabels" -}}
app.kubernetes.io/name: {{ include "backend-module.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
The names of the enabled configuration profiles as a JSON list, in name order.
`enabled` is a boolean, or a string that tpl renders to "true", or to "false"
or nothing, so a profile can follow other values.
Usage: include "backend-module.enabledProfiles" . | fromJsonArray
*/}}
{{- define "backend-module.enabledProfiles" -}}
{{- $names := list -}}
{{- range $name, $profile := .Values.configurationProfiles -}}
{{- $enabled := $profile.enabled -}}
{{- if kindIs "string" $enabled -}}
{{- $rendered := tpl $enabled $ | trim -}}
{{- if not (has $rendered (list "true" "false" "")) -}}
{{- fail (printf "configurationProfiles.%s.enabled must render to true or false, not %q" $name $rendered) -}}
{{- end -}}
{{- $enabled = eq $rendered "true" -}}
{{- end -}}
{{- if $enabled -}}
{{- $names = append $names $name -}}
{{- end -}}
{{- end -}}
{{- toJson $names -}}
{{- end -}}

{{/*
Whether an enabled configuration profile reads the cluster's ServiceAccount
issuer discovery documents (OIDC configuration and JWKS) with the pod's own
ServiceAccount token. Renders "true" or nothing.
*/}}
{{- define "backend-module.serviceAccountIssuerDiscovery" -}}
{{- range $name := include "backend-module.enabledProfiles" . | fromJsonArray }}
{{- if (index $.Values.configurationProfiles $name).serviceAccountIssuerDiscovery }}true{{ end }}
{{- end }}
{{- end }}
