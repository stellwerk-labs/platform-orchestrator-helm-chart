{{- define "cnpg-databases.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "cnpg-databases.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "cnpg-databases.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "cnpg-databases.labels" -}}
helm.sh/chart: {{ include "cnpg-databases.chart" . }}
{{ include "cnpg-databases.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "cnpg-databases.selectorLabels" -}}
app.kubernetes.io/name: {{ include "cnpg-databases.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "cnpg-databases.imageMajor" -}}
{{- $tag := last (splitList ":" (first (splitList "@" (. | default "")))) -}}
{{- if regexMatch "^[0-9]+([._-]|$)" $tag -}}
{{- regexFind "^[0-9]+" $tag -}}
{{- end -}}
{{- end -}}
