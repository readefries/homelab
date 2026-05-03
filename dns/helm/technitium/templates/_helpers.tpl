{{- define "technitium.name" -}}
technitium
{{- end -}}

{{- define "technitium.fullname" -}}
{{- .Release.Name -}}
{{- end -}}

{{- define "technitium.labels" -}}
app.kubernetes.io/name: {{ include "technitium.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
{{- end -}}

{{- define "technitium.selectorLabels" -}}
app.kubernetes.io/name: {{ include "technitium.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}