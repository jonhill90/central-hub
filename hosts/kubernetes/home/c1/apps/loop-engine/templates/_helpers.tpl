{{- /*
The guards, before anything renders: confirmed a real boolean; with it, the full sha of the source, a port and a facts-db port
from 1 to 65535, a run limit from 1 to 64 (dispatch.MAX_CONCURRENT), plain names for every store and connection value, and at
least one client.
*/ -}}
{{- define "loopengine.checks" -}}
{{- $v := .Values }}
{{- if not (kindIs "bool" $v.confirmed) }}
{{- fail "confirmed must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $v.confirmed }}
{{- if not (regexMatch "^[0-9a-f]{40}$" (toString $v.source.commit)) }}
{{- fail "confirmed true needs source.commit, the full sha of a main commit that holds source.path" }}
{{- end }}
{{- if not (hasPrefix "https://" (toString $v.source.repoURL)) }}
{{- fail "confirmed true needs source.repoURL, an https clone URL read with no token" }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_/-]*$" (toString $v.source.path)) }}
{{- fail "confirmed true needs source.path, a plain relative path with no .." }}
{{- end }}
{{- range $key, $port := dict "port" $v.port "factsDb.port" $v.factsDb.port }}
{{- if not (and (kindIs "float64" $port) (eq (float64 (int $port)) $port) (gt (int $port) 0) (lt (int $port) 65536)) }}
{{- fail (printf "confirmed true needs %s, a whole number from 1 to 65535" $key) }}
{{- end }}
{{- end }}
{{- $n := $v.maxConcurrentRuns }}
{{- if not (and (kindIs "float64" $n) (eq (float64 (int $n)) $n) (ge (int $n) 1) (le (int $n) 64)) }}
{{- fail "confirmed true needs maxConcurrentRuns, a whole number from 1 to 64" }}
{{- end }}
{{- range $key := list "store" "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $v.token $key))) }}
{{- fail (printf "confirmed true needs token.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- range $key := list "namespace" "name" "host" "database" "user" "store" "key" "property" "issuer" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $v.factsDb $key))) }}
{{- fail (printf "confirmed true needs factsDb.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- if not $v.clients }}
{{- fail "confirmed true needs clients, the namespaces and pod names that may reach port" }}
{{- end }}
{{- range $v.clients }}
{{- if not (and .namespace .name) }}
{{- fail "each entry of clients needs namespace and name" }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
