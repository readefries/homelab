{{- define "codeberg-runner.fullname" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "codeberg-runner.labels" -}}
app.kubernetes.io/name: codeberg-runner
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end -}}

{{- define "codeberg-runner.selectorLabels" -}}
app.kubernetes.io/name: codeberg-runner
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "codeberg-runner.configMapName" -}}
{{- printf "%s-config" (include "codeberg-runner.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "codeberg-runner.runnerTokenSecretName" -}}
{{- .Values.runnerToken.secretName }}
{{- end -}}
