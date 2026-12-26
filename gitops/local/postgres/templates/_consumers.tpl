{{- define "postgres.consumers" -}}
{{- $consumers := list -}}
{{- range .Values.global.databases -}}
{{- $consumers = append $consumers . -}}
{{- end -}}
{{- range $name, $app := .Values.global.apps -}}
{{- if $app.database -}}
{{- $consumers = append $consumers (dict "name" $name "namespace" "apps") -}}
{{- end -}}
{{- end -}}
{{- toJson (dict "items" $consumers) -}}
{{- end -}}
