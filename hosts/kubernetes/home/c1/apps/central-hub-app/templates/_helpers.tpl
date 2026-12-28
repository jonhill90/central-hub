{{- /*
The notebook sync script: clone agent-notebook (depth 1) with the read-only token, or fetch it again. The token is read from
its file each time (it is replaced every 30 minutes) and goes to git in the environment, never in an argument or a log line.
once: clone if there is a token, then stop; otherwise loop every syncSeconds.
*/ -}}
{{- define "hub.notebookSync" -}}
set -u
export HOME=/tmp GIT_TERMINAL_PROMPT=0
dest=/notebook/repo
sync() {
  tok=$(cat /var/run/hub/feed-token/notebook-token 2>/dev/null || true)
  if [ -z "$tok" ]; then echo "notebook-sync: no token yet"; return 0; fi
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader
  GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$tok" | base64 | tr -d '\n')"
  export GIT_CONFIG_VALUE_0
  if [ -d "$dest/.git" ]; then
    timeout 45 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 -C "$dest" fetch --quiet --depth 1 origin main && git -C "$dest" reset --quiet --hard FETCH_HEAD && echo "notebook-sync: at $(git -C "$dest" rev-parse --short HEAD)" || echo "notebook-sync: fetch failed"
  else
    rm -rf "$dest.tmp"
    timeout 45 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 clone --quiet --depth 1 --branch main {{ .v.feed.notebookRepo | quote }} "$dest.tmp" && mv "$dest.tmp" "$dest" && echo "notebook-sync: cloned $(git -C "$dest" rev-parse --short HEAD)" || echo "notebook-sync: clone failed"
  fi
  return 0
}
{{- if .once }}
sync
exit 0
{{- else }}
while true; do sync; sleep {{ .v.feed.syncSeconds }}; done
{{- end }}
{{- end -}}

{{- /*
The fact graph's guards (spec 0013-c1-facts-graph-postgres-and-delivery, Track B): both switches real booleans, confirmed
only with enabled, every connection value set when enabled, and never the SQLite file and the database at once (the reader
refuses both, so the chart does too). The file is a plain path inside the notebook checkout.
*/ -}}
{{- define "hub.factsDbChecks" -}}
{{- $f := .v.factsDb }}
{{- if not (and (kindIs "bool" $f.enabled) (kindIs "bool" $f.confirmed)) }}
{{- fail "factsDb.enabled and factsDb.confirmed must be real booleans (true or false), not quoted strings" }}
{{- end }}
{{- if and $f.confirmed (not $f.enabled) }}
{{- fail "factsDb.confirmed true needs factsDb.enabled true" }}
{{- end }}
{{- if $f.enabled }}
{{- if .file }}
{{- fail (printf "factsDb.enabled true and %s set: the reader refuses a SQLite file and a database at once; set one" .fileKey) }}
{{- end }}
{{- range $key := list "namespace" "name" "host" "database" "user" "store" "key" "property" "issuer" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $f $key))) }}
{{- fail (printf "factsDb.enabled true needs factsDb.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- if not (and (kindIs "float64" $f.port) (gt (int $f.port) 0) (lt (int $f.port) 65536)) }}
{{- fail "factsDb.enabled true needs factsDb.port, a number from 1 to 65535" }}
{{- end }}
{{- end }}
{{- with .file }}
{{- if or (not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString .))) (contains ".." (toString .)) }}
{{- fail (printf "%s must be a relative path inside the notebook checkout, with no .." $.fileKey) }}
{{- end }}
{{- end }}
{{- end -}}

{{- /*
The fact graph's objects in this namespace: a small Certificate on the lab's ClusterIssuer, whose Secret carries the issuing CA
as ca.crt (the leaf is never used; the same delivery as apps/mealie, templates/lab-ca.yaml), and, with factsDb.confirmed,
facts_reader's password as a libpq password file (host:port:database:user:password, with \ and : escaped as libpq reads them).
Only that one property of c1/facts-db: never the loader's or the owner's.
*/ -}}
{{- define "hub.factsDbObjects" -}}
{{- $v := .v }}
{{- $f := $v.factsDb }}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: {{ $v.name }}-facts-db-ca
  namespace: {{ .ns }}
spec:
  secretName: {{ $v.name }}-facts-db-ca
  dnsNames:
    - {{ $v.name }}.{{ .ns }}.svc
  privateKey:
    algorithm: ECDSA
    size: 256
  issuerRef:
    name: {{ $f.issuer }}
    kind: ClusterIssuer
{{- if $f.confirmed }}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $v.name }}-facts-db
  namespace: {{ .ns }}
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: {{ $f.store }}
  target:
    name: {{ $v.name }}-facts-db
    creationPolicy: Owner
    template:
      data:
        pgpass: |
          {{ $f.host }}:{{ int $f.port }}:{{ $f.database }}:{{ $f.user }}:{{ "{{" }} .password | replace `\` `\\` | replace `:` `\:` {{ "}}" }}
  data:
    - secretKey: password
      remoteRef: {key: {{ $f.key }}, property: {{ $f.property }}}
{{- end }}
{{- end -}}

{{- /*
The loop control guards (spec 0025 of the app repository), as hub-mcp's: both switches real booleans, confirmed only with
enabled, and when enabled, plain names for the store and the target, a whole port from 1 to 65535, url exactly the loop-engine
Service on that port (so the egress rule and the URL can't drift apart), and at least one admin group (an empty list admits
nobody).
*/ -}}
{{- define "hub.loopControlChecks" -}}
{{- $l := .v.loopControl }}
{{- if not (and (kindIs "bool" $l.enabled) (kindIs "bool" $l.confirmed)) }}
{{- fail "loopControl.enabled and loopControl.confirmed must be real booleans (true or false), not quoted strings" }}
{{- end }}
{{- if and $l.confirmed (not $l.enabled) }}
{{- fail "loopControl.confirmed true needs loopControl.enabled true" }}
{{- end }}
{{- if $l.enabled }}
{{- range $key := list "namespace" "appName" "secretStore" "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $l $key))) }}
{{- fail (printf "loopControl.enabled true needs loopControl.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- if not (and (kindIs "float64" $l.port) (eq (float64 (int $l.port)) $l.port) (gt (int $l.port) 0) (lt (int $l.port) 65536)) }}
{{- fail "loopControl.enabled true needs loopControl.port, a whole number from 1 to 65535" }}
{{- end }}
{{- if ne (toString $l.url) (printf "http://%s.%s.svc:%d" $l.appName $l.namespace (int $l.port)) }}
{{- fail "loopControl.enabled true needs loopControl.url, exactly http://<appName>.<namespace>.svc:<port>" }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*(,[A-Za-z0-9_][A-Za-z0-9_./-]*)*$" (toString $l.adminGroups)) }}
{{- fail "loopControl.enabled true needs loopControl.adminGroups, a comma-separated list of group names" }}
{{- end }}
{{- end }}
{{- end -}}

{{- /*
loop-engine's bearer token, property loopControl.property of loopControl.key only, as Secret <name>-loop-engine-token: the same
token loop-engine's own chart checks every call against.
*/ -}}
{{- define "hub.loopControlObjects" -}}
{{- $v := .v }}
{{- $l := $v.loopControl }}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $v.name }}-loop-engine-token
  namespace: {{ .ns }}
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: {{ $l.secretStore }}
  target:
    name: {{ $v.name }}-loop-engine-token
    creationPolicy: Owner
  data:
    - secretKey: api-token
      remoteRef: {key: {{ $l.key }}, property: {{ $l.property }}}
{{- end -}}

{{- define "hub.publicExceptions" -}}
# Every IPv4 block that is not public unicast (IANA's special-purpose registry, RFC 6890): "this network", private,
# CGNAT, loopback, link-local, IETF protocol assignments, the three documentation nets, 6to4 relay, benchmarking,
# multicast and reserved (with broadcast). The same list as loop-engine's; test_loop_engine_chart.sh holds them equal.
except: [0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24,
         192.0.2.0/24, 192.88.99.0/24, 192.168.0.0/16, 198.18.0.0/15, 198.51.100.0/24, 203.0.113.0/24,
         224.0.0.0/4, 240.0.0.0/4]
{{- end -}}
