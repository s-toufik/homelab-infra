{{- define "llm-gateway.deployment" -}}
{{- $provider := required (printf "llm-gateway: no provider %s" .entry.provider) (index .root.Values.providers .entry.provider) }}
  - model_name: {{ .name | quote }}
    litellm_params:
      model: {{ printf "%s/%s" $provider.prefix .entry.model | quote }}
      {{- with $provider.apiBase }}
      api_base: {{ . | quote }}
      {{- end }}
      api_key: {{ ternary (printf "os.environ/%s" $provider.key) "none" (not (empty $provider.key)) | quote }}
      timeout: {{ $provider.timeout }}
      order: {{ add1 .index }}
    {{- with .mode }}
    model_info:
      mode: {{ . }}
    {{- end }}
{{- end -}}

{{- define "llm-gateway.config" -}}
model_list:
{{- range $name, $chain := .Values.models }}
{{- range $index, $entry := concat $chain $.Values.fallbacks }}
{{ include "llm-gateway.deployment" (dict "root" $ "name" $name "entry" $entry "index" $index) }}
{{- end }}
{{- end }}
{{- range $name, $group := .Values.speech }}
{{- range $index, $entry := $group.chain }}
{{ include "llm-gateway.deployment" (dict "root" $ "name" $name "entry" $entry "index" $index "mode" $group.mode) }}
{{- end }}
{{- end }}
litellm_settings:
  drop_params: true
  callbacks: [prometheus]
  require_auth_for_metrics_endpoint: false
router_settings:
  num_retries: 0
  allowed_fails: 1
  cooldown_time: {{ .Values.cooldownSeconds }}
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
{{- end -}}
