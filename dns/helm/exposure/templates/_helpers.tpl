{{- define "dns-exposure.name" -}}
dns-exposure
{{- end }}

{{- define "dns-exposure.labels" -}}
app.kubernetes.io/name: {{ include "dns-exposure.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
