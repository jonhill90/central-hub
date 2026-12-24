{{- /*
The notebook sync script, as central-hub-app's: clone the notebook at feed.notebookRepo (depth 1) with the read-only token, or fetch it again. The
token is read from its file each time (it is replaced every 30 minutes) and goes to git in the environment, never in an argument
or a log line. once: clone if there is a token, then stop; otherwise loop every syncSeconds.
*/ -}}
{{- define "hubmcp.notebookSync" -}}
set -u
export HOME=/tmp GIT_TERMINAL_PROMPT=0
dest=/notebook/repo
sync() {
  tok=$(cat /var/run/hub/feed-token/notebook-token 2>/dev/null || true)
  if [ -z "$tok" ]; then echo "notebook-sync: no token yet"; return 0; fi
  export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=http.extraHeader
  GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$tok" | base64 | tr -d '\n')"
  export GIT_CONFIG_VALUE_0
  export GIT_CONFIG_KEY_1=http.lowSpeedLimit GIT_CONFIG_VALUE_1=1000
  export GIT_CONFIG_KEY_2=http.lowSpeedTime GIT_CONFIG_VALUE_2=30
  if [ -d "$dest/.git" ]; then
    timeout 120 git -C "$dest" fetch --quiet --depth 1 origin main &&
      git -C "$dest" reset --quiet --hard FETCH_HEAD &&
      echo "notebook-sync: at $(git -C "$dest" rev-parse --short HEAD)" ||
      echo "notebook-sync: fetch failed"
  else
    rm -rf "$dest.tmp"
    timeout 120 git clone --quiet --depth 1 --branch main {{ .v.feed.notebookRepo | quote }} "$dest.tmp" &&
      mv "$dest.tmp" "$dest" &&
      echo "notebook-sync: cloned $(git -C "$dest" rev-parse --short HEAD)" ||
      echo "notebook-sync: clone failed"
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
{{- define "hubmcp.factsDbChecks" -}}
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
{{- define "hubmcp.factsDbObjects" -}}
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
The loop control guards (spec 0024 of the app repository): both switches real booleans, confirmed only with enabled, and when
enabled, plain names for the store and the target, a whole port from 1 to 65535, url exactly the loop-engine Service on that
port (so the egress rule and the URL can't drift apart), and at least one admin group (an empty list admits nobody).
*/ -}}
{{- define "hubmcp.loopControlChecks" -}}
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
{{- define "hubmcp.loopControlObjects" -}}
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

{{- /*
The opt-in read-only memory bridge guards (memory_bridge.py, D-0046 rule 16): both switches real booleans,
confirmed only with enabled, and when enabled: bare https:// upstreamURL on default HTTPS or :443 only, valid
vps-egress proxy target (.svc.cluster.local FQDN matching name/namespace/port), strict collection allowlist
excluding mem0migrations, plain names for secretStore/key/property, and a whole timeoutSeconds in 1..10.
*/ -}}
{{- define "hubmcp.memoryChecks" -}}
{{- $m := .v.memory }}
{{- if not (and (kindIs "bool" $m.enabled) (kindIs "bool" $m.confirmed)) }}
{{- fail "memory.enabled and memory.confirmed must be real booleans (true or false), not quoted strings" }}
{{- end }}
{{- if and $m.confirmed (not $m.enabled) }}
{{- fail "memory.confirmed true needs memory.enabled true" }}
{{- end }}
{{- if $m.enabled }}
{{- if not (regexMatch "^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*(:443)?$" (toString $m.upstreamURL)) }}
{{- fail "memory.enabled true needs memory.upstreamURL, a bare https://<host>[:443] origin (default HTTPS or :443 only) with no path, query or trailing slash" }}
{{- end }}
{{- $p := $m.proxy }}
{{- $dnsLabel := "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" }}
{{- range $pkey := list "name" "namespace" }}
{{- if not (regexMatch $dnsLabel (toString (index $p $pkey))) }}
{{- fail (printf "memory.enabled true needs memory.proxy.%s, a DNS label" $pkey) }}
{{- end }}
{{- end }}
{{- $pp := $p.port }}
{{- $ppWhole := or (kindIs "int" $pp) (kindIs "int64" $pp) (and (kindIs "float64" $pp) (eq (float64 (int $pp)) $pp)) }}
{{- if not (and $ppWhole (gt (int $pp) 0) (le (int $pp) 65535)) }}
{{- fail "memory.enabled true needs memory.proxy.port, a whole number from 1 to 65535" }}
{{- end }}
{{- $wantProxy := printf "http://%s.%s.svc.cluster.local:%v" (toString $p.name) (toString $p.namespace) $p.port }}
{{- if ne (toString $p.proxyURL) $wantProxy }}
{{- fail "memory.enabled true needs memory.proxy.proxyURL, http://<name>.<namespace>.svc.cluster.local:<port> (never the short .svc form)" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9][a-z0-9_-]{0,63}(,[a-z0-9][a-z0-9_-]{0,63})*$" (toString $m.collections)) }}
{{- fail "memory.enabled true needs memory.collections, a comma-separated list of valid collection names" }}
{{- end }}
{{- if has "mem0migrations" (splitList "," (toString $m.collections)) }}
{{- fail "memory.collections must not include mem0migrations" }}
{{- end }}
{{- range $key := list "secretStore" "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $m $key))) }}
{{- fail (printf "memory.enabled true needs memory.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- $t := $m.timeoutSeconds }}
{{- $isWhole := or (kindIs "int" $t) (kindIs "int64" $t) (and (kindIs "float64" $t) (eq (float64 (int $t)) $t)) }}
{{- if not (and $isWhole (gt (int $t) 0) (le (int $t) 10)) }}
{{- fail "memory.enabled true needs memory.timeoutSeconds, a whole number from 1 to 10" }}
{{- end }}
{{- end }}
{{- end -}}

{{- /*
The memory facade's dedicated bearer token, property memory.property of memory.key only, as Secret
<name>-memory-facade-token (read from /run/secrets/memory-facade/token by memory_bridge.py).
*/ -}}
{{- define "hubmcp.memoryObjects" -}}
{{- $v := .v }}
{{- $m := $v.memory }}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $v.name }}-memory-facade-token
  namespace: {{ .ns }}
spec:
  refreshInterval: 1h
  secretStoreRef:
    kind: ClusterSecretStore
    name: {{ $m.secretStore }}
  target:
    name: {{ $v.name }}-memory-facade-token
    creationPolicy: Owner
  data:
    - secretKey: token
      remoteRef: {key: {{ $m.key }}, property: {{ $m.property }}}
{{- end -}}
