{{- define "pocket-id.fullname" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "pocket-id.labels" -}}
app.kubernetes.io/name: pocket-id
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end -}}

{{- define "pocket-id.selectorLabels" -}}
app.kubernetes.io/name: pocket-id
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
