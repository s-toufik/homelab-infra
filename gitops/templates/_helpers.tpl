{{- define "homelab.merge" -}}
{{- $base := .base -}}
{{- range $key, $value := .overlay -}}
{{- if and (kindIs "map" $value) (kindIs "map" (get $base $key)) -}}
{{- include "homelab.merge" (dict "base" (get $base $key) "overlay" $value) -}}
{{- else -}}
{{- $_ := set $base $key $value -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "homelab.file" -}}
{{- $content := .root.Files.Get .path -}}
{{- if $content -}}
{{- if .render -}}
{{- $content = tpl $content (dict "site" .root.Values.site "cluster" .cluster "Template" .root.Template) -}}
{{- end -}}
{{- $parsed := $content | fromYaml -}}
{{- if hasKey $parsed "Error" -}}
{{- fail (printf "%s: %s" .path (get $parsed "Error")) -}}
{{- end -}}
{{- include "homelab.merge" (dict "base" .values "overlay" $parsed) -}}
{{- end -}}
{{- end -}}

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
{{- range $name, $component := .root.Values.components -}}
{{- if and (has $.cluster $component.clusters) (ne $component.namespace "kube-system") -}}
{{- $_ := set $namespaces $component.namespace (index $.root.Values.podSecurity $component.namespace | default "baseline") -}}
{{- end -}}
{{- end -}}
{{- if and .root.Values.apps (eq .cluster "workloads") -}}
{{- $_ := set $namespaces "apps" (index .root.Values.podSecurity "apps" | default "baseline") -}}
{{- end -}}
{{- toJson $namespaces -}}
{{- end -}}

{{- define "homelab.values" -}}
{{- $values := dict -}}
{{- $folder := printf "values/%s" .name -}}
{{- include "homelab.file" (dict "root" .root "values" $values "path" (printf "%s/common.yaml" $folder)) -}}
{{- include "homelab.file" (dict "root" .root "values" $values "path" (printf "%s/%s.yaml" $folder .cluster)) -}}
{{- include "homelab.file" (dict "root" .root "values" $values "path" (printf "%s/site.yaml" $folder) "render" true "cluster" .cluster) -}}
{{- if eq (toString .component.chart) "local" -}}
{{- include "homelab.merge" (dict "base" $values "overlay" (dict "global" (dict "site" .root.Values.site "cluster" .cluster "apps" .root.Values.apps "images" .root.Values.images "namespaces" (include "homelab.namespaces" . | fromJson)))) -}}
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
