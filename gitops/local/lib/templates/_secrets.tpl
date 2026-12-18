{{- define "lib.generated" -}}
apiVersion: external-secrets.io/v1alpha1
kind: PushSecret
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
spec:
  refreshInterval: 1h
  updatePolicy: IfNotExists
  deletionPolicy: None
  secretStoreRefs:
    - kind: ClusterSecretStore
      name: openbao
  selector:
    generatorRef:
      apiVersion: generators.external-secrets.io/v1alpha1
      kind: ClusterGenerator
      name: {{ .generator | default "password" }}
  data:
    - match:
        secretKey: password
        remoteRef:
          remoteKey: {{ .key }}
          property: {{ .property | default "password" }}
{{- end -}}

{{- define "lib.external" -}}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
spec:
  refreshInterval: 15m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: {{ .name }}
    {{- with .template }}
    template:
      {{- toYaml . | nindent 6 }}
    {{- end }}
  {{- if .data }}
  data:
    {{- range $secretKey, $source := .data }}
    - secretKey: {{ $secretKey }}
      remoteRef:
        key: {{ $source.key }}
        property: {{ $source.property }}
    {{- end }}
  {{- else }}
  dataFrom:
    - extract:
        key: {{ .key }}
  {{- end }}
{{- end -}}

{{- define "lib.ingress" -}}
{{- $proxyGroup := .proxyGroup | default "ingress" -}}
{{- $tags := dict "ingress" "tag:k8s-ingress" "telemetry" "tag:hub-telemetry" -}}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    tailscale.com/proxy-group: {{ $proxyGroup }}
    tailscale.com/tags: {{ required (printf "no tag for proxy group %s" $proxyGroup) (get $tags $proxyGroup) }}
spec:
  ingressClassName: tailscale
  tls:
    - hosts:
        - {{ .host }}
  rules:
    - http:
        paths:
          {{- range .paths }}
          - path: {{ .path | default "/" }}
            pathType: Prefix
            backend:
              service:
                name: {{ .service }}
                port:
                  number: {{ .port }}
          {{- end }}
{{- end -}}
