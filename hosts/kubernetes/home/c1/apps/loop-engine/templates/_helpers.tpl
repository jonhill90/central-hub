{{- /*
The guards, before anything renders: confirmed a real boolean; with it, the full sha of the source, a port and a facts-db port
from 1 to 65535, a run limit from 1 to 64 (dispatch.MAX_CONCURRENT), plain names for every store and connection value, and at
least one client; with providerSecrets.enabled (a real boolean) true, a store, an absolute mountPath and at least one entry,
each a distinct secretKey with no / and a plain key and property; liveWorkbench.enabled a real boolean, and true only with
at least one source of a live key or worker: providerSecrets.enabled true, secretVault.backend k8s-secret or openbao, or
workerToken.enabled true; factsDb.user facts_loader or loop_app only with its own password property; secretVault.backend
disabled, k8s-secret or openbao, with k8s-secret a secretName that is a Kubernetes name and none of the chart's own Secrets,
and with openbao an https address, a plain role, auth and KV mounts, a prefix of 1 to 8 plain segments, a CA ConfigMap that
is a Kubernetes name, and the store's namespace and port;
workerToken.enabled a real boolean, and true only with a secretName that is a Kubernetes name and none of the chart's own
Secrets, a plain secretKey, a plain store, key and property, and a key and property that are not the API token's or the
database password's; liveBoxes.enabled a real boolean, and true only with a namespace that is a Kubernetes name and not
the release's own, default or a kube- one, and an image pinned by digest; liveBoxes.boxTokens a real boolean and liveBoxes.tty
off or k8s, each on only with liveBoxes.enabled true; paperclip.enabled a real boolean and paperclip.companyId a string (empty or a Paperclip company id); scheduler.enabled a real boolean, and true only with a tickSeconds from 1 to 3600;
vpsEgress.enabled a real boolean, and true only with a host that is a DNS name and not an IP, a proxy namespace and name that are
Kubernetes names, a port from 1 to 65535 and a proxyURL of http://<name>.<namespace>.svc.cluster.local:<port>;
localLlm.enabled a real boolean, and true only with the zone from the root Application, a host that is one DNS label, an IPv4 /32
cidr, embeddingsPort and system1Port from 1 to 65535, system1PolicyMode off, advisory or fail_closed, an absolute non-conflicting
mountPath, a Kubernetes secretName distinct from every other Secret of the chart, a plain secretKey with no /, plain store, key and
property, and a key#property distinct from the API token, worker token and database password;
starterSeed.enabled a real boolean; workerRoute.enabled a real boolean, and true only with workerToken.enabled true, a host that is one DNS label, plain names for
the Gateway and its hostSuffix, and the zone from the root Application; ragSync.enabled a real boolean, and true only with a five-field
numeric cron schedule, https clone URLs for docsRepo and notebookRepo, plain names for feedStore and feedKey, a positive corpusSize
and an activeDeadlineSeconds from 1 to 86400.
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
{{- $ps := $v.providerSecrets }}
{{- if not (kindIs "bool" $ps.enabled) }}
{{- fail "providerSecrets.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $ps.enabled }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString $ps.store)) }}
{{- fail "providerSecrets.enabled true needs providerSecrets.store, a plain name (letters, digits, _ . / -)" }}
{{- end }}
{{- if not (regexMatch "^(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$" (toString $ps.mountPath)) }}
{{- fail "providerSecrets.enabled true needs providerSecrets.mountPath, an absolute path with no .." }}
{{- end }}
{{- if not $ps.entries }}
{{- fail "providerSecrets.enabled true needs entries, each {secretKey, key, property}" }}
{{- end }}
{{- $seen := dict }}
{{- range $e := $ps.entries }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_.-]*$" (toString $e.secretKey)) }}
{{- fail "each entry of providerSecrets.entries needs secretKey, a Secret key with no / (each / of the path as __)" }}
{{- end }}
{{- if hasKey $seen (toString $e.secretKey) }}
{{- fail (printf "providerSecrets.entries names secretKey %s twice" $e.secretKey) }}
{{- end }}
{{- $_ := set $seen (toString $e.secretKey) true }}
{{- range $key := list "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $e $key))) }}
{{- fail (printf "each entry of providerSecrets.entries needs %s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- if not (kindIs "bool" $v.liveWorkbench.enabled) }}
{{- fail "liveWorkbench.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- $pairs := dict "facts_loader" "loader-password" "loop_app" "loop-app-password" }}
{{- range $user, $prop := $pairs }}
{{- if and (eq (toString $v.factsDb.user) $user) (ne (toString $v.factsDb.property) $prop) }}
{{- fail (printf "factsDb.user %s needs factsDb.property %s, its own password" $user $prop) }}
{{- end }}
{{- if and (eq (toString $v.factsDb.property) $prop) (ne (toString $v.factsDb.user) $user) }}
{{- fail (printf "factsDb.property %s is %s's password; set factsDb.user %s with it" $prop $user $user) }}
{{- end }}
{{- end }}
{{- $sv := $v.secretVault }}
{{- if not (and (kindIs "string" $sv.backend) (has $sv.backend (list "disabled" "k8s-secret" "openbao"))) }}
{{- fail "secretVault.backend must be disabled, k8s-secret or openbao" }}
{{- end }}
{{- if eq $sv.backend "openbao" }}
{{- $ob := $sv.openbao | default dict }}
{{- /* The app's own checks (secret_vault.py): https only, plain mount and role names, a prefix of at most 8 segments. */ -}}
{{- if not (regexMatch "^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$" (toString $ob.address)) }}
{{- fail "secretVault.backend openbao needs secretVault.openbao.address, the store's https origin (https://host[:port], no path)" }}
{{- end }}
{{- range $key := list "role" "authMount" "kvMount" }}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$" (toString (index $ob $key))) }}
{{- fail (printf "secretVault.backend openbao needs secretVault.openbao.%s, a plain name (letters, digits, _ . -)" $key) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}(/[A-Za-z0-9][A-Za-z0-9_.-]{0,63}){0,7}$" (toString $ob.prefix)) }}
{{- fail "secretVault.backend openbao needs secretVault.openbao.prefix, 1 to 8 plain segments joined by /" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$" (toString $ob.caConfigMap)) }}
{{- fail "secretVault.backend openbao needs secretVault.openbao.caConfigMap, the name of a ConfigMap here with the store's ca.crt" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString $ob.namespace)) }}
{{- fail "secretVault.backend openbao needs secretVault.openbao.namespace, the store's namespace" }}
{{- end }}
{{- if eq (toString $ob.namespace) $.Release.Namespace }}
{{- fail "secretVault.openbao.namespace is this release's own; the store runs in its own namespace" }}
{{- end }}
{{- $p := $ob.port }}
{{- if not (and (or (kindIs "float64" $p) (kindIs "int64" $p)) (eq (float64 (int $p)) (float64 $p)) (gt (int $p) 0) (lt (int $p) 65536)) }}
{{- fail "secretVault.backend openbao needs secretVault.openbao.port, a whole number from 1 to 65535" }}
{{- end }}
{{- end }}
{{- if eq $sv.backend "k8s-secret" }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$" (toString $sv.secretName)) }}
{{- fail "secretVault.backend k8s-secret needs secretVault.secretName, a Kubernetes name" }}
{{- end }}
{{- range $own := list "api-token" "facts-db" "facts-db-ca" "providers" "feed-token" "local-llm" }}
{{- if eq (toString $sv.secretName) (printf "%s-%s" $v.name $own) }}
{{- fail (printf "secretVault.secretName %s is the chart's own Secret; name one only the vault uses" $sv.secretName) }}
{{- end }}
{{- end }}
{{- end }}
{{- $wt := $v.workerToken }}
{{- if not (kindIs "bool" $wt.enabled) }}
{{- fail "workerToken.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $wt.enabled }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$" (toString $wt.secretName)) }}
{{- fail "workerToken.enabled true needs workerToken.secretName, a Kubernetes name" }}
{{- end }}
{{- $own := list (printf "%s-api-token" $v.name) (printf "%s-facts-db" $v.name) (printf "%s-facts-db-ca" $v.name) (printf "%s-providers" $v.name) (printf "%s-feed-token" $v.name) (printf "%s-local-llm" $v.name) }}
{{- if or (has (toString $wt.secretName) $own) (eq (toString $wt.secretName) (toString $sv.secretName)) }}
{{- fail (printf "workerToken.secretName %s is another Secret of the chart; the worker token is its own" $wt.secretName) }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9_.-]+$" (toString $wt.secretKey)) }}
{{- fail "workerToken.enabled true needs workerToken.secretKey, a Secret key (letters, digits, _ . -)" }}
{{- end }}
{{- range $key := list "store" "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $wt $key))) }}
{{- fail (printf "workerToken.enabled true needs workerToken.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- /* Never the API token or the database password: the worker token is its own value, read from its own property. */ -}}
{{- $apiToken := printf "%s#%s" (toString $v.token.key) (toString $v.token.property) }}
{{- $taken := list $apiToken (printf "%s#%s" (toString $v.factsDb.key) (toString $v.factsDb.property)) }}
{{- if has (printf "%s#%s" (toString $wt.key) (toString $wt.property)) $taken }}
{{- fail (printf "workerToken.property %s of %s is another secret of the chart; the worker token is its own property" $wt.property $wt.key) }}
{{- end }}
{{- end }}
{{- /* A live run calls its provider with a key from the OpenBao mount or the vault, or hands its turn to the worker. */ -}}
{{- if and $v.liveWorkbench.enabled (not (or $ps.enabled (has $sv.backend (list "k8s-secret" "openbao")) $wt.enabled)) }}
{{- fail "liveWorkbench.enabled true needs providerSecrets.enabled true, secretVault.backend k8s-secret or openbao, or workerToken.enabled true: a live run needs a provider key or a harness worker" }}
{{- end }}
{{- $lb := $v.liveBoxes }}
{{- if not (kindIs "bool" $lb.enabled) }}
{{- fail "liveBoxes.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $lb.enabled }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString $lb.namespace)) }}
{{- fail "liveBoxes.enabled true needs liveBoxes.namespace, a Kubernetes namespace name" }}
{{- end }}
{{- if or (eq (toString $lb.namespace) $.Release.Namespace) (eq (toString $lb.namespace) "default") (hasPrefix "kube-" (toString $lb.namespace)) }}
{{- fail (printf "liveBoxes.namespace %s must be a namespace of the boxes alone" $lb.namespace) }}
{{- end }}
{{- /* The app's box_runner pattern: with no image, or one without a digest, a launch would pull a tag that can move. */ -}}
{{- if not (regexMatch "^[a-z0-9][a-z0-9./:_-]{0,200}@sha256:[0-9a-f]{64}$" (toString $lb.image)) }}
{{- fail "liveBoxes.enabled true needs liveBoxes.image, pinned by digest (name@sha256:<64 hex>)" }}
{{- end }}
{{- end }}
{{- /* App spec 0058's box tokens and terminal act on live boxes only; the app's tty `local` runs a shell on the server. */ -}}
{{- if not (kindIs "bool" $lb.boxTokens) }}
{{- fail "liveBoxes.boxTokens must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if and $lb.boxTokens (not $lb.enabled) }}
{{- fail "liveBoxes.boxTokens true needs liveBoxes.enabled true: a box token is minted for a live box only" }}
{{- end }}
{{- if not (and (kindIs "string" $lb.tty) (has $lb.tty (list "off" "k8s"))) }}
{{- fail "liveBoxes.tty must be off or k8s" }}
{{- end }}
{{- if and (eq $lb.tty "k8s") (not $lb.enabled) }}
{{- fail "liveBoxes.tty k8s needs liveBoxes.enabled true: the terminal is a live box's pod exec" }}
{{- end }}
{{- $watchImg := default "" $lb.watchImage }}
{{- if not (kindIs "string" $watchImg) }}
{{- fail "liveBoxes.watchImage must be a string (empty or name@sha256:<64 hex>)" }}
{{- end }}
{{- if and $lb.enabled (ne $watchImg "") }}
{{- if not (regexMatch "^[a-z0-9][a-z0-9./:_-]{0,200}@sha256:[0-9a-f]{64}$" $watchImg) }}
{{- fail "liveBoxes.watchImage must be pinned by digest (name@sha256:<64 hex>)" }}
{{- end }}
{{- end }}
{{- $sc := default (dict) $v.screens }}
{{- range $sk := list "ttydUrl" "nekoUrl" "novncUrl" }}
{{- $sv := default "" (index $sc $sk) }}
{{- if not (kindIs "string" $sv) }}
{{- fail (printf "screens.%s must be a string" $sk) }}
{{- end }}
{{- if and (ne $sv "") (not (regexMatch "^https?://[a-zA-Z0-9._-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/?#\\[\\]@!$&'()*+,;=%-]*)?$" $sv)) }}
{{- fail (printf "screens.%s must be a valid ASCII http(s) URL without credentials or whitespace" $sk) }}
{{- end }}
{{- if ne $sv "" }}
{{- $m := regexFind ":[0-9]{1,5}(/|$)" (trimPrefix "https://" (trimPrefix "http://" $sv)) }}
{{- if ne $m "" }}
{{- $p := atoi (trimSuffix "/" (trimPrefix ":" $m)) }}
{{- if or (lt $p 1) (gt $p 65535) }}
{{- fail (printf "screens.%s port %d must be between 1 and 65535" $sk $p) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- $pc := $v.paperclip }}
{{- if not (kindIs "bool" $pc.enabled) }}
{{- fail "paperclip.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if not (kindIs "string" $pc.companyId) }}
{{- fail "paperclip.companyId must be a string (empty or a Paperclip company id)" }}
{{- end }}
{{- if and (ne $pc.companyId "") (not (regexMatch "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$" $pc.companyId)) }}
{{- fail "paperclip.companyId must be a Paperclip company id (1 to 64 letters, digits, '_' or '-')" }}
{{- end }}
{{- $ve := $v.vpsEgress }}
{{- if not (kindIs "bool" $ve.enabled) }}
{{- fail "vpsEgress.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $ve.enabled }}
{{- /* The app's own checks (egress_proxy.py): the VPS by name only, never an address literal; the proxy on .svc.cluster.local. */ -}}
{{- $h := toString $ve.host }}
{{- if or (not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$" $h)) (regexMatch "^[0-9.]+$" $h) }}
{{- fail "vpsEgress.enabled true needs vpsEgress.host, the VPS's tailnet DNS name (never an IP), set by the root Application (vpsEgressHost)" }}
{{- end }}
{{- range $key := list "namespace" "name" }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString (index $ve $key))) }}
{{- fail (printf "vpsEgress.enabled true needs vpsEgress.%s, a Kubernetes name" $key) }}
{{- end }}
{{- end }}
{{- $p := $ve.port }}
{{- if not (and (or (kindIs "float64" $p) (kindIs "int64" $p)) (eq (float64 (int $p)) (float64 $p)) (gt (int $p) 0) (lt (int $p) 65536)) }}
{{- fail "vpsEgress.enabled true needs vpsEgress.port, a whole number from 1 to 65535" }}
{{- end }}
{{- if not (regexMatch "^http://[a-z0-9.-]+\\.svc\\.cluster\\.local:[0-9]+$" (toString $ve.proxyURL)) }}
{{- fail "vpsEgress.enabled true needs vpsEgress.proxyURL, http://<service>.<namespace>.svc.cluster.local:<port> (the app refuses the short .svc form)" }}
{{- end }}
{{- if ne (toString $ve.proxyURL) (printf "http://%s.%s.svc.cluster.local:%d" (toString $ve.name) (toString $ve.namespace) (int $p)) }}
{{- fail "vpsEgress.proxyURL must name the proxy the NetworkPolicy lets the pod reach: http://<name>.<namespace>.svc.cluster.local:<port>" }}
{{- end }}
{{- end }}
{{- $ll := $v.localLlm }}
{{- if not (kindIs "bool" $ll.enabled) }}
{{- fail "localLlm.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $ll.enabled }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$" (toString $v.zone)) }}
{{- fail "localLlm.enabled true needs zone, set by the root Application (needsZone)" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString $ll.host)) }}
{{- fail "localLlm.enabled true needs localLlm.host, one DNS label" }}
{{- end }}
{{- $cidr := toString $ll.cidr }}
{{- if or (not (regexMatch "^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])/32$" $cidr)) (eq $cidr "0.0.0.0/32") }}
{{- fail "localLlm.enabled true needs localLlm.cidr, an IPv4 /32 address (set by the root Application from localLlmCidr)" }}
{{- end }}
{{- range $key, $port := dict "embeddingsPort" $ll.embeddingsPort "system1Port" $ll.system1Port }}
{{- if not (and (or (kindIs "float64" $port) (kindIs "int64" $port)) (eq (float64 (int $port)) (float64 $port)) (gt (int $port) 0) (lt (int $port) 65536)) }}
{{- fail (printf "localLlm.enabled true needs localLlm.%s, a whole number from 1 to 65535" $key) }}
{{- end }}
{{- end }}
{{- if not (and (kindIs "string" $ll.system1PolicyMode) (has $ll.system1PolicyMode (list "off" "advisory" "fail_closed"))) }}
{{- fail "localLlm.enabled true needs localLlm.system1PolicyMode, one of off, advisory or fail_closed" }}
{{- end }}
{{- if not (regexMatch "^(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$" (toString $ll.mountPath)) }}
{{- fail "localLlm.enabled true needs localLlm.mountPath, an absolute path with no .." }}
{{- end }}
{{- $mp := trimSuffix "/" (toString $ll.mountPath) }}
{{- $takenMounts := list "/app" "/tmp" "/var/run/loop-engine/facts-db" "/var/run/loop-engine/facts-db-ca" "/var/run/loop-engine/openbao-ca" (trimSuffix "/" (toString $ps.mountPath)) }}
{{- range $taken := $takenMounts }}
{{- if or (eq $mp $taken) (hasPrefix (printf "%s/" $taken) $mp) (hasPrefix (printf "%s/" $mp) $taken) }}
{{- fail (printf "localLlm.mountPath %s conflicts with another mount of the server container (%s)" $ll.mountPath $taken) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$" (toString $ll.secretName)) }}
{{- fail "localLlm.enabled true needs localLlm.secretName, a Kubernetes name" }}
{{- end }}
{{- $llOwn := list (printf "%s-api-token" $v.name) (printf "%s-facts-db" $v.name) (printf "%s-facts-db-ca" $v.name) (printf "%s-providers" $v.name) (printf "%s-feed-token" $v.name) (toString $sv.secretName) (toString $wt.secretName) }}
{{- if has (toString $ll.secretName) $llOwn }}
{{- fail (printf "localLlm.secretName %s is another Secret of the chart; localLlm is its own" $ll.secretName) }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_.-]*$" (toString $ll.secretKey)) }}
{{- fail "localLlm.enabled true needs localLlm.secretKey, a Secret key with no / (letters, digits, _ . -)" }}
{{- end }}
{{- range $key := list "store" "key" "property" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $ll $key))) }}
{{- fail (printf "localLlm.enabled true needs localLlm.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- $llTaken := list (printf "%s#%s" (toString $v.token.key) (toString $v.token.property)) (printf "%s#%s" (toString $wt.key) (toString $wt.property)) (printf "%s#%s" (toString $v.factsDb.key) (toString $v.factsDb.property)) }}
{{- if has (printf "%s#%s" (toString $ll.key) (toString $ll.property)) $llTaken }}
{{- fail (printf "localLlm.property %s of %s is another secret of the chart; localLlm is its own property" $ll.property $ll.key) }}
{{- end }}
{{- end }}
{{- $sch := $v.scheduler }}
{{- if not (kindIs "bool" $sch.enabled) }}
{{- fail "scheduler.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $sch.enabled }}
{{- $t := $sch.tickSeconds }}
{{- /* A whole number from values.yaml (float64) or --set (int64); a quoted string or a fraction is refused. */ -}}
{{- if not (and (or (kindIs "float64" $t) (kindIs "int64" $t)) (eq (float64 (int $t)) (float64 $t)) (ge (int $t) 1) (le (int $t) 3600)) }}
{{- fail "scheduler.enabled true needs scheduler.tickSeconds, a whole number from 1 to 3600" }}
{{- end }}
{{- end }}
{{- if not (kindIs "bool" $v.starterSeed.enabled) }}
{{- fail "starterSeed.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- $wr := $v.workerRoute }}
{{- if not (kindIs "bool" $wr.enabled) }}
{{- fail "workerRoute.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $wr.enabled }}
{{- if not (and (kindIs "bool" $wt.enabled) $wt.enabled) }}
{{- fail "workerRoute.enabled true needs workerToken.enabled true: the route is for the worker token, never the admin token" }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString $wr.host)) }}
{{- fail "workerRoute.enabled true needs workerRoute.host, one DNS label" }}
{{- end }}
{{- range $key := list "name" "namespace" "hostSuffix" }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$" (toString (index $wr.gateway $key))) }}
{{- fail (printf "workerRoute.enabled true needs workerRoute.gateway.%s, a plain DNS name" $key) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$" (toString $v.zone)) }}
{{- fail "workerRoute.enabled true needs zone, set by the root Application (needsZone)" }}
{{- end }}
{{- end }}
{{- $rs := $v.ragSync }}
{{- if not (kindIs "bool" $rs.enabled) }}
{{- fail "ragSync.enabled must be a real boolean (true or false), not a quoted string" }}
{{- end }}
{{- if $rs.enabled }}
{{- /* Each field numeric, in its range: *, n, n-m, each with an optional /step, comma-separated (same as facts-db refresh). */ -}}
{{- $cron := list }}
{{- range $n := list "[0-5]?[0-9]" "([01]?[0-9]|2[0-3])" "([1-9]|[12][0-9]|3[01])" "([1-9]|1[0-2])" "[0-7]" }}
{{- $item := printf "(\\*|%s(-%s)?)(/[1-9][0-9]*)?" $n $n }}
{{- $cron = append $cron (printf "%s(,%s)*" $item $item) }}
{{- end }}
{{- if not (regexMatch (printf "^%s$" (join " " $cron)) (toString $rs.schedule)) }}
{{- fail "ragSync.enabled true needs ragSync.schedule, a five-field numeric cron schedule, each field in its range" }}
{{- end }}
{{- range $span := regexFindAll "[0-9]+-[0-9]+" (toString $rs.schedule) -1 }}
{{- $ends := splitList "-" $span }}
{{- if gt (atoi (first $ends)) (atoi (last $ends)) }}
{{- fail (printf "ragSync.enabled true needs ragSync.schedule, a five-field numeric cron schedule: range %s runs backwards" $span) }}
{{- end }}
{{- end }}
{{- range $key := list "docsRepo" "notebookRepo" }}
{{- if not (regexMatch "^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?/[A-Za-z0-9._/-]+$" (toString (index $rs $key))) }}
{{- fail (printf "ragSync.enabled true needs ragSync.%s, an https clone URL" $key) }}
{{- end }}
{{- end }}
{{- range $key := list "feedStore" "feedKey" }}
{{- if not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_./-]*$" (toString (index $rs $key))) }}
{{- fail (printf "ragSync.enabled true needs ragSync.%s, a plain name (letters, digits, _ . / -)" $key) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[1-9][0-9]*([KMGTPE]i?)?$" (toString $rs.corpusSize)) }}
{{- fail "ragSync.enabled true needs ragSync.corpusSize, a positive Kubernetes size quantity" }}
{{- end }}
{{- $ad := $rs.activeDeadlineSeconds }}
{{- if not (and (or (kindIs "float64" $ad) (kindIs "int64" $ad)) (eq (float64 (int $ad)) (float64 $ad)) (ge (int $ad) 1) (le (int $ad) 86400)) }}
{{- fail "ragSync.enabled true needs ragSync.activeDeadlineSeconds, a whole number from 1 to 86400" }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
