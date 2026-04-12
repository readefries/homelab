{{- define "orbital-sync.name" -}}
orbital-sync
{{- end }}

{{- define "orbital-sync.fullname" -}}
{{- .Release.Name -}}
{{- end }}

{{- define "orbital-sync.labels" -}}
app.kubernetes.io/name: {{ include "orbital-sync.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
