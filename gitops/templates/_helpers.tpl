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
{{- $_ := set $values "global" (dict "site" .root.Values.site "apps" .root.Values.apps "consoles" .root.Values.consoles "databases" .root.Values.databases "images" .root.Values.images "namespaces" (include "homelab.namespaces" .root | fromJson)) -}}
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

{{- define "homelab.github" -}}
{{- regexReplaceAll "/[^/]+$" (trimSuffix ".git" (required "site.repository is required" .site.repository)) "" -}}
{{- end -}}

{{- define "homelab.map" -}}
{{- $settings := .map -}}
{{- $kinds := list "ui" "app" "agent" "tool" "data" "platform" "observability" "outside" -}}
{{- $arrows := list "call" "data" "sign-in" "telemetry" "secret" "delivery" "runs" -}}
{{- $declared := list -}}
{{- range $name, $app := .apps -}}
{{- range $id, $spec := $app.map | default dict -}}
{{- $declared = append $declared (dict "id" $id "namespace" "apps" "spec" $spec) -}}
{{- end -}}
{{- end -}}
{{- range $name, $component := .components -}}
{{- range $id, $spec := $component.map | default dict -}}
{{- $declared = append $declared (dict "id" $id "namespace" $component.namespace "spec" $spec) -}}
{{- end -}}
{{- end -}}
{{- $namespaces := dict -}}
{{- $apis := dict -}}
{{- $owners := dict -}}
{{- range $entry := $declared -}}
{{- $_ := set $namespaces $entry.id $entry.namespace -}}
{{- with $entry.spec.api -}}{{- $_ := set $apis $entry.id . -}}{{- end -}}
{{- end -}}
{{- range $name, $app := .apps -}}
{{- $_ := set $namespaces $name "apps" -}}
{{- with $app.role -}}{{- $_ := set $owners . $name -}}{{- end -}}
{{- with $app.path -}}{{- $_ := set $apis $name . -}}{{- end -}}
{{- end -}}
{{- $nodes := list -}}
{{- $edges := list -}}
{{- $ids := dict -}}
{{- $databases := $settings.databases -}}
{{- $topics := $settings.topics -}}
{{- range $name, $app := .apps -}}
{{- $nodes = append $nodes (dict "id" $name "label" $name "kind" ($app.kind | default "app") "description" ($app.description | default "") "namespace" "apps") -}}
{{- $_ := set $ids $name true -}}
{{- range $target := $app.calls -}}
{{- $edges = append $edges (dict "from" $name "to" $target "label" (index $apis $target | default "") "kind" "call") -}}
{{- end -}}
{{- with $app.client -}}
{{- range $role := .roles -}}
{{- with index $owners $role -}}{{- $edges = append $edges (dict "from" $name "to" . "label" $role "kind" "call") -}}{{- end -}}
{{- end -}}
{{- $edges = append $edges (dict "from" $name "to" $settings.identity "label" "service token" "kind" "sign-in") -}}
{{- end -}}
{{- if eq ($app.kind | default "") "ui" -}}
{{- $edges = append $edges (dict "from" $name "to" $settings.identity "label" "sign-in" "kind" "sign-in") -}}
{{- end -}}
{{- if $app.database -}}
{{- $id := printf "%s/%s" $databases $name -}}
{{- $nodes = append $nodes (dict "id" $id "label" $name "kind" "data" "group" $databases "description" (printf "The database of %s" $name) "namespace" (index $namespaces $databases | default "")) -}}
{{- $_ := set $ids $id true -}}
{{- $edges = append $edges (dict "from" $name "to" $id "label" "its database" "kind" "data") -}}
{{- end -}}
{{- with $app.kafka -}}
{{- range $verb, $names := dict "writes" (.write | default list) "reads" (.read | default list) -}}
{{- range $topic := $names -}}
{{- $id := printf "%s/%s" $topics $topic -}}
{{- if not (hasKey $ids $id) -}}
{{- $nodes = append $nodes (dict "id" $id "label" $topic "kind" "data" "group" $topics "description" (printf "The %s topic" $topic) "namespace" (index $namespaces $topics | default "")) -}}
{{- $_ := set $ids $id true -}}
{{- end -}}
{{- $edges = append $edges (dict "from" $name "to" $id "label" $verb "kind" "data") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $app.secrets -}}
{{- $edges = append $edges (dict "from" $name "to" $settings.secrets "label" "its secrets" "kind" "secret") -}}
{{- end -}}
{{- $edges = append $edges (dict "from" $name "to" $settings.telemetry "label" "OTLP" "kind" "telemetry") -}}
{{- end -}}
{{- range $entry := $declared -}}
{{- $id := $entry.id -}}
{{- if not (hasKey $.apps $id) -}}
{{- if hasKey $ids $id -}}{{- fail (printf "map: two nodes are named %s" $id) -}}{{- end -}}
{{- $kind := required (printf "map: node %s needs a kind" $id) $entry.spec.kind -}}
{{- $node := dict "id" $id "label" ($entry.spec.label | default $id) "kind" $kind "description" ($entry.spec.description | default "") "namespace" $entry.namespace -}}
{{- with $entry.spec.group -}}{{- $_ := set $node "group" . -}}{{- end -}}
{{- $nodes = append $nodes $node -}}
{{- $_ := set $ids $id true -}}
{{- end -}}
{{- range $entry.spec.links -}}
{{- $edges = append $edges (dict "from" $id "to" .to "label" (.label | default "") "kind" (.kind | default "call")) -}}
{{- end -}}
{{- end -}}
{{- range .databases -}}
{{- if not .connectTo -}}
{{- $id := printf "%s/%s" $databases .name -}}
{{- $nodes = append $nodes (dict "id" $id "label" .name "kind" "data" "group" $databases "description" (printf "The database of %s" .name) "namespace" (index $namespaces $databases | default "")) -}}
{{- $_ := set $ids $id true -}}
{{- if hasKey $namespaces .name -}}
{{- $edges = append $edges (dict "from" .name "to" $id "label" "its database" "kind" "data") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $name, $console := .consoles -}}
{{- $edges = append $edges (dict "from" $settings.consoles "to" ($console.node | default $name) "label" $name "kind" "call") -}}
{{- end -}}
{{- range $id, $spec := $settings.outside -}}
{{- if hasKey $ids $id -}}{{- fail (printf "map: two nodes are named %s" $id) -}}{{- end -}}
{{- $nodes = append $nodes (dict "id" $id "label" ($spec.label | default $id) "kind" "outside" "description" ($spec.description | default "")) -}}
{{- $_ := set $ids $id true -}}
{{- end -}}
{{- range $nodes -}}
{{- if not (has .kind $kinds) -}}{{- fail (printf "map: node %s has the kind %s, not one of %s" .id .kind (join ", " $kinds)) -}}{{- end -}}
{{- with .group -}}{{- if not (hasKey $ids .) -}}{{- fail (printf "map: the group %s is no node" .) -}}{{- end -}}{{- end -}}
{{- end -}}
{{- range $edges -}}
{{- if not (has .kind $arrows) -}}{{- fail (printf "map: the arrow %s to %s has the kind %s, not one of %s" .from .to .kind (join ", " $arrows)) -}}{{- end -}}
{{- range $end := list .from .to -}}
{{- if not (hasKey $ids $end) -}}{{- fail (printf "map: an arrow names %s, which is no node" $end) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson (dict "nodes" $nodes "edges" $edges) | replace "'" "\\u0027" -}}
{{- end -}}

