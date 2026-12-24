{{- define "llm-gateway.name" -}}
{{- printf "%s/%s" .provider (base .model) -}}
{{- end -}}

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
    model_info:
      mode: {{ .mode }}
{{- end -}}

{{- define "llm-gateway.config" -}}
{{- $names := dict }}
model_list:
{{- range $model := .Values.models }}
{{- $name := include "llm-gateway.name" $model }}
{{- if hasKey $names $name }}
{{- fail (printf "llm-gateway: two models are named %s" $name) }}
{{- end }}
{{- $_ := set $names $name true }}
{{- $chain := list $model }}
{{- range $fallback := $.Values.fallbacks }}
{{- if not (and (eq $fallback.provider $model.provider) (eq $fallback.model $model.model)) }}
{{- $chain = append $chain $fallback }}
{{- end }}
{{- end }}
{{- range $index, $entry := $chain }}
{{ include "llm-gateway.deployment" (dict "root" $ "name" $name "entry" $entry "index" $index "mode" "chat") }}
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
  model_group_alias:
    default:
      model: {{ include "llm-gateway.name" (first .Values.models) | quote }}
      hidden: true
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
{{- end -}}
