{{- define "chat.agents" -}}
{{- $agents := list -}}
{{- range $name, $app := .Values.global.apps -}}
{{- if eq ($app.kind | default "") "agent" -}}
{{- $id := required (printf "chat: agent %s has no values.env.AGENT" $name) ((($app.values | default dict).env | default dict).AGENT) -}}
{{- $agents = append $agents (dict "id" $id "name" (replace "-" " " $id | title) "description" ($app.description | default "")) -}}
{{- end -}}
{{- end -}}
{{- toJson $agents -}}
{{- end -}}
