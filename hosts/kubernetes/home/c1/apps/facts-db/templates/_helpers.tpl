{{- /*
pg_hba.conf: sockets inside the pod for the owner; from the network only the two roles, only over TLS, only to this database.
With loopSchema.enabled, the owner too, over TLS, for the loop-schema Job; the NetworkPolicy lets only that Job's pods, the
load Job's and the two clients' reach 5432. With loopApp.enabled, loop-engine's own role loop_app too, over TLS.
*/ -}}
{{- define "facts-db.pgHba" -}}
{{- $v := .Values -}}
local   all  all  scram-sha-256
hostssl {{ $v.database }}  facts_loader,facts_reader  0.0.0.0/0  scram-sha-256
hostssl {{ $v.database }}  facts_loader,facts_reader  ::/0  scram-sha-256
{{- if and (kindIs "bool" $v.loopSchema.enabled) $v.loopSchema.enabled }}
hostssl {{ $v.database }}  postgres  0.0.0.0/0  scram-sha-256
hostssl {{ $v.database }}  postgres  ::/0  scram-sha-256
{{- end }}
{{- if and (kindIs "bool" $v.loopApp.enabled) $v.loopApp.enabled }}
hostssl {{ $v.database }}  loop_app  0.0.0.0/0  scram-sha-256
hostssl {{ $v.database }}  loop_app  ::/0  scram-sha-256
{{- end }}
{{- end }}
