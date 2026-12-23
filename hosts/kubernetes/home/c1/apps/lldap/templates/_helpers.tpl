{{- /*
Input checks for apps/lldap (D-0039). Fail closed on quoted booleans, unpinned images, invalid ports,
unsupported secret stores, missing LDAPS Secret, or OPNsense CIDRs outside /32 / without LDAPS.
*/ -}}
{{- define "lldap.checks" -}}
{{- $v := .Values }}
{{- if not (kindIs "bool" $v.confirmed) }}
{{- fail "confirmed must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if not (kindIs "bool" $v.ldaps.enabled) }}
{{- fail "ldaps.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- $store := toString ($v.secrets.store | default "") }}
{{- if not (has $store (list "" "openbao")) }}
{{- fail "secrets.store must be empty or openbao (store c1 does not allow namespace identity)" }}
{{- end }}
{{- if $v.confirmed }}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString $v.name)) }}
{{- fail "name must be a valid Kubernetes resource name" }}
{{- end }}
{{- if not (regexMatch "@sha256:[0-9a-f]{64}$" (toString $v.image)) }}
{{- fail "image must be pinned by an explicit @sha256 digest" }}
{{- end }}
{{- range $key, $port := dict "ports.ldap" $v.ports.ldap "ports.ldaps" $v.ports.ldaps "ports.http" $v.ports.http }}
{{- $isInt := or (kindIs "int64" $port) (and (kindIs "float64" $port) (eq (float64 (int $port)) $port)) }}
{{- if not (and $isInt (gt (int $port) 1023) (lt (int $port) 65536)) }}
{{- fail (printf "%s must be an unprivileged integer port from 1024 to 65535" $key) }}
{{- end }}
{{- end }}
{{- if or (eq (int $v.ports.ldap) (int $v.ports.ldaps)) (eq (int $v.ports.ldap) (int $v.ports.http)) (eq (int $v.ports.ldaps) (int $v.ports.http)) }}
{{- fail "ports.ldap, ports.ldaps and ports.http must be distinct" }}
{{- end }}
{{- if not (regexMatch "^dc=[A-Za-z0-9-]+(,dc=[A-Za-z0-9-]+)*$" (toString $v.ldap.baseDn)) }}
{{- fail "ldap.baseDn must be a valid dc=... LDAP base DN" }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9._-]+$" (toString $v.ldap.userDn)) }}
{{- fail "ldap.userDn must be a plain LDAP username" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString $v.secrets.secretName)) }}
{{- fail "secrets.secretName must be a valid Kubernetes Secret name" }}
{{- end }}
{{- if eq $store "openbao" }}
{{- if not (regexMatch "^c1/[a-z0-9][a-z0-9/-]*$" (toString $v.secrets.key)) }}
{{- fail "secrets.key must be under c1/ when secrets.store is openbao" }}
{{- end }}
{{- end }}
{{- if not (toString ($v.storage.className | default "")) }}
{{- fail "storage.className must be set (local-path for k8s_backup restic coverage per D-0039 rule 6)" }}
{{- end }}
{{- if not (toString ($v.storage.size | default "")) }}
{{- fail "storage.size must be set" }}
{{- end }}
{{- if $v.ldaps.enabled }}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString ($v.ldaps.secretName | default ""))) }}
{{- fail "ldaps.enabled true needs ldaps.secretName, a valid Kubernetes TLS Secret name" }}
{{- end }}
{{- end }}
{{- if not $v.networkPolicy.keycloakSelector }}
{{- fail "networkPolicy.keycloakSelector must not be empty" }}
{{- end }}
{{- $cidrs := $v.networkPolicy.opnsenseCidrs | default list }}
{{- if and $cidrs (not $v.ldaps.enabled) }}
{{- fail "networkPolicy.opnsenseCidrs requires ldaps.enabled true (OPNsense uses LDAPS only per D-0039 rule 3)" }}
{{- end }}
{{- range $cidr := $cidrs }}
{{- $s := toString $cidr }}
{{- if or (not (regexMatch "^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])/32$" $s)) (eq $s "0.0.0.0/32") }}
{{- fail (printf "networkPolicy.opnsenseCidrs entry %q must be a non-zero IPv4 /32 CIDR" $s) }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
