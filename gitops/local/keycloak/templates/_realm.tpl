{{- define "keycloak.roles" -}}
{{- $roles := list -}}
{{- range $name, $app := .Values.global.apps -}}
{{- with $app.role -}}{{- $roles = append $roles . -}}{{- end -}}
{{- range $app.extraRoles -}}{{- $roles = append $roles . -}}{{- end -}}
{{- end -}}
{{- toJson (dict "items" ($roles | uniq | sortAlpha)) -}}
{{- end -}}

{{- define "keycloak.clients" -}}
{{- $clients := dict -}}
{{- range $name, $app := .Values.global.apps -}}
{{- with $app.client -}}{{- $_ := set $clients $name . -}}{{- end -}}
{{- end -}}
{{- toJson $clients -}}
{{- end -}}

{{- define "keycloak.platformClients" -}}
{{- $clients := deepCopy .Values.platformClients -}}
{{- with .Values.global.consoles -}}
{{- $_ := set $clients $.Values.consoles.client (dict "hosts" (keys . | sortAlpha) "redirects" (list $.Values.consoles.redirect)) -}}
{{- end -}}
{{- toJson $clients -}}
{{- end -}}

{{- define "keycloak.secretEnv" -}}
{{- . | upper | replace "-" "_" }}_CLIENT_SECRET
{{- end -}}
