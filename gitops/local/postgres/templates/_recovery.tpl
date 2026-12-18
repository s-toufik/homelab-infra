{{- define "postgres.recovery" -}}
{{- $restore := .Values.restore -}}
{{- $source := required "restore.serverName is required" $restore.serverName -}}
{{- if eq $source .Values.backup.serverName -}}
{{- fail "restore.serverName and backup.serverName must differ: a restored cluster archives to a new, empty folder" -}}
{{- end -}}
{{- if and $restore.backupID $restore.targetTime -}}
{{- fail "set restore.backupID or restore.targetTime, not both" -}}
{{- end -}}
bootstrap:
  recovery:
    source: origin
    {{- if $restore.backupID }}
    recoveryTarget:
      backupID: {{ $restore.backupID | quote }}
      targetImmediate: true
    {{- else if $restore.targetTime }}
    recoveryTarget:
      targetTime: {{ $restore.targetTime | quote }}
    {{- end }}
externalClusters:
  - name: origin
    plugin:
      name: barman-cloud.cloudnative-pg.io
      parameters:
        barmanObjectName: garage
        serverName: {{ $source }}
{{- end -}}
