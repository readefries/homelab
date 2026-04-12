{{- define "unbound.name" -}}
unbound
{{- end }}

{{- define "unbound.fullname" -}}
{{- .Release.Name -}}
{{- end }}

{{- define "unbound.labels" -}}
app.kubernetes.io/name: {{ include "unbound.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "unbound.selectorLabels" -}}
app.kubernetes.io/name: {{ include "unbound.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
