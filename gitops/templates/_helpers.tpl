{{- define "homelab.release" -}}
{{- $path := printf "releases/%s.yaml" .chart -}}
{{- $content := .root.Files.Get $path -}}
{{- if $content -}}
{{- $pin := $content | fromYaml -}}
{{- if hasKey $pin "Error" -}}
{{- fail (printf "%s: %s" $path (get $pin "Error")) -}}
{{- end -}}
{{- required (printf "%s: version is required" $path) $pin.version -}}
{{- end -}}
{{- end -}}

{{- define "homelab.namespaces" -}}
{{- $namespaces := dict -}}
{{- range $name, $component := .Values.components -}}
{{- if ne $component.namespace "kube-system" -}}
{{- $_ := set $namespaces $component.namespace (index $.Values.podSecurity $component.namespace | default "baseline") -}}
{{- end -}}
{{- end -}}
{{- if .Values.apps -}}
{{- $_ := set $namespaces "apps" (index .Values.podSecurity "apps" | default "baseline") -}}
{{- end -}}
{{- toJson $namespaces -}}
{{- end -}}

{{- define "homelab.values" -}}
{{- $path := printf "values/%s.yaml" .name -}}
{{- $values := dict -}}
{{- with .root.Files.Get $path -}}
{{- $values = tpl . (dict "site" $.root.Values.site "Template" $.root.Template) | fromYaml -}}
{{- if hasKey $values "Error" -}}
{{- fail (printf "%s: %s" $path (get $values "Error")) -}}
{{- end -}}
{{- end -}}
{{- if eq (toString .component.chart) "local" -}}
{{- $_ := set $values "global" (dict "site" .root.Values.site "apps" .root.Values.apps "consoles" .root.Values.consoles "images" .root.Values.images "namespaces" (include "homelab.namespaces" .root | fromJson)) -}}
{{- end -}}
{{- toYaml $values -}}
{{- end -}}

{{- define "homelab.source" -}}
{{- if eq (toString .component.chart) "local" -}}
repoURL: {{ required "site.repository is required" .root.Values.site.repository }}
path: gitops/local/{{ .name }}
targetRevision: {{ required "site.revision is required" .root.Values.site.revision | quote }}
{{- else -}}
{{- $source := required (printf "versions.yaml has no chart for %s" .name) (index .root.Values.charts .name) -}}
repoURL: {{ required (printf "versions.yaml has no repo for %s" .name) $source.repo }}
chart: {{ $source.chart | default .name }}
targetRevision: {{ required (printf "versions.yaml has no version for %s" .name) $source.version | quote }}
{{- end -}}
{{- end -}}

{{- define "homelab.syncPolicy" -}}
automated:
  prune: true
  selfHeal: true
syncOptions:
  - ServerSideApply=true
  - RespectIgnoreDifferences=true
  - SkipDryRunOnMissingResource=true
retry:
  limit: -1
  backoff:
    duration: 10s
    factor: 2
    maxDuration: 5m
{{- end -}}
