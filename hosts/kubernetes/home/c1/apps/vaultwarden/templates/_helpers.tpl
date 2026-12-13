{{- define "vaultwarden.host" -}}
{{ .Values.hostName }}.{{ .Values.gateway.hostSuffix }}.{{ required "zone: set by the root Application (k8s_gitops_source_zone)" .Values.zone }}
{{- end -}}
{{- define "vaultwarden.shortHost" -}}
{{ .Values.hostName }}.{{ required "zone: set by the root Application (k8s_gitops_source_zone)" .Values.zone }}
{{- end -}}
{{- /* DOMAIN, the address the web vault and the clients use: the short name with shortNames, else the long one. */ -}}
{{- define "vaultwarden.publicHost" -}}
{{- if .Values.gateway.shortNames -}}
{{ include "vaultwarden.shortHost" . }}
{{- else -}}
{{ include "vaultwarden.host" . }}
{{- end -}}
{{- end -}}
