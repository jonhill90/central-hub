{{- /*
pg_hba.conf: on the pod's own socket, the owner postgres by peer (the server's own OS user, uid 999, so the nightly
pg_dumpall of c1-backup-volumes.sh, run in the container, needs no password) and every other role with a password; from the
network only the two roles, only over TLS, only to this database.
With loopSchema.enabled, the owner too, over TLS, for the loop-schema Job; the NetworkPolicy lets only that Job's pods, the
load Job's and the two clients' reach 5432. With loopApp.enabled, loop-engine's own role loop_app too, over TLS.
*/ -}}
{{- define "facts-db.pgHba" -}}
{{- $v := .Values -}}
local   all  postgres  peer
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

{{- /*
Shared live-export pod spec for both CronJob/facts-db-refresh and Job/facts-db-load (when refresh.enabled is true),
so Argo CD syncs run the exact same sparse-clone + facts_export.py dump + psql pipeline as the scheduled refresh
and never overwrite docs/ facts with a stale static export file.
*/ -}}
{{- define "facts-db.refreshPodSpec" -}}
{{- $v := .Values -}}
{{- $ns := .Release.Namespace -}}
{{- $l := $v.load -}}
{{- $r := $v.refresh -}}
{{- $docsRepo := "" -}}
{{- if not (kindIs "invalid" $r.docsRepo) -}}
{{- $docsRepo = toString $r.docsRepo -}}
{{- end -}}
restartPolicy: Never
serviceAccountName: {{ $v.name }}
automountServiceAccountToken: false
securityContext:
  runAsNonRoot: true
  runAsUser: {{ $v.uid }}
  runAsGroup: {{ $v.uid }}
  fsGroup: {{ $v.uid }}
  seccompProfile: {type: RuntimeDefault}
initContainers:
  # Sparse-clones docsRepo anonymously first (when set), then clones the notebook with the read-only feed token in
  # the environment (URL-scoped GIT_CONFIG_COUNT/http.extraHeader with http.followRedirects=false, never in an
  # argument or log line). No token or no exporter: the Job fails.
  - name: clone
    image: {{ $l.gitImage }}
    command: [/bin/sh, -c]
    args:
      - |
        set -eu
        export HOME=/tmp GIT_TERMINAL_PROMPT=0
{{- if $docsRepo }}
        rm -rf /notebook/central-hub
        git clone --quiet --depth 1 --filter=blob:none --sparse --branch main "$DOCS_REPO" /notebook/central-hub
        git -C /notebook/central-hub sparse-checkout set docs
        test -d /notebook/central-hub/docs
{{- end }}
        tok=$(cat /var/run/facts-db/feed-token/notebook-token)
        export GIT_CONFIG_COUNT=2
        export GIT_CONFIG_KEY_0="http.${REPO_URL}.extraHeader"
        GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$tok" | base64 | tr -d '\n')"
        export GIT_CONFIG_VALUE_0
        export GIT_CONFIG_KEY_1=http.followRedirects
        export GIT_CONFIG_VALUE_1=false
        git clone --quiet --depth 1 --branch main "$REPO_URL" /notebook/repo
        git -C /notebook/repo rev-parse HEAD > /notebook/head.sha
        test -f "/notebook/repo/$EXPORT_SCRIPT"
    env:
      - {name: REPO_URL, value: {{ $l.notebookRepo | quote }}}
      - {name: EXPORT_SCRIPT, value: {{ $r.script | quote }}}
{{- if $docsRepo }}
      - {name: DOCS_REPO, value: {{ $docsRepo | quote }}}
{{- end }}
    resources:
      requests: {cpu: 20m, memory: 64Mi}
      limits: {memory: 512Mi}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: [ALL]}
    volumeMounts:
      - {name: notebook, mountPath: /notebook}
      - {name: feed-token, mountPath: /var/run/facts-db/feed-token, readOnly: true}
      - {name: tmp, mountPath: /tmp}
  # No token and no network use: the exporter reads the checkout and writes the export. An empty export fails the Job,
  # so psql never runs on nothing.
  - name: export
    image: {{ $r.pythonImage }}
    command: [/bin/sh, -c]
    args:
      - |
        set -eu
        cd /notebook/repo
{{- if $docsRepo }}
        python3 -I -B "/notebook/repo/$EXPORT_SCRIPT" dump --notebook-sha "$(cat /notebook/head.sha)" --docs-dir /notebook/central-hub/docs > /notebook/facts-live.sql
{{- else }}
        python3 -I -B "/notebook/repo/$EXPORT_SCRIPT" dump --notebook-sha "$(cat /notebook/head.sha)" > /notebook/facts-live.sql
{{- end }}
        test -s /notebook/facts-live.sql
    env:
      - {name: HOME, value: /tmp}
      - {name: EXPORT_SCRIPT, value: {{ $r.script | quote }}}
    resources:
      requests: {cpu: 20m, memory: 64Mi}
      limits: {memory: 256Mi}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: [ALL]}
    volumeMounts:
      - {name: notebook, mountPath: /notebook}
      - {name: tmp, mountPath: /tmp}
containers:
  # Only facts_loader's password, read from its file into psql's environment.
  - name: load
    image: {{ $v.image }}
    command: [/bin/sh, -c]
    args:
      - |
        set -eu
        PGPASSWORD=$(cat /var/run/facts-db/credentials/loader-password)
        export PGPASSWORD
        exec psql -X --single-transaction -v ON_ERROR_STOP=1 -d "$LOAD_DSN" -f /notebook/facts-live.sql
    env:
      - {name: LOAD_DSN, value: {{ printf "host=%s.%s.svc port=%d dbname=%s user=facts_loader sslmode=verify-full sslrootcert=/var/run/facts-db/tls/ca.crt" $v.name $ns (int $v.port) $v.database | quote }}}
    resources:
      requests: {cpu: 20m, memory: 64Mi}
      limits: {memory: 256Mi}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: [ALL]}
    volumeMounts:
      - {name: notebook, mountPath: /notebook, readOnly: true}
      - {name: loader, mountPath: /var/run/facts-db/credentials, readOnly: true}
      - {name: ca, mountPath: /var/run/facts-db/tls, readOnly: true}
      - {name: tmp, mountPath: /tmp}
volumes:
  - name: notebook
    emptyDir: {sizeLimit: {{ $l.notebookSize }}}
  - name: tmp
    emptyDir: {sizeLimit: 64Mi}
  - name: feed-token
    secret:
      secretName: {{ $v.name }}-feed-token
      items: [{key: notebook-token, path: notebook-token}]
  - name: loader
    secret:
      secretName: {{ $v.name }}-credentials
      defaultMode: 0440
      items: [{key: loader-password, path: loader-password}]
  - name: ca
    secret:
      secretName: {{ $v.name }}-tls
      items: [{key: ca.crt, path: ca.crt}]
{{- end }}
