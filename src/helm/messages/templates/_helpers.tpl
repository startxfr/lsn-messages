{{/*
Name of the chart.
*/}}
{{- define "messages.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name, truncated at 63 characters (DNS naming spec). A release name that contains the chart name is used as is.
*/}}
{{- define "messages.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "messages.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "messages.selectorLabels" -}}
app.kubernetes.io/name: {{ include "messages.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "messages.labels" -}}
helm.sh/chart: {{ include "messages.chart" . }}
{{ include "messages.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Labels and selector labels of a component. Requires (list <top level scope> <component>).
Job and CronJob pods carry a component of their own, so no Service, PodDisruptionBudget or monitor selects them (as Docs D11).
*/}}
{{- define "messages.common.labels" -}}
{{- include "messages.labels" (index . 0) }}
app.kubernetes.io/component: {{ index . 1 }}
{{- end }}
{{- define "messages.common.selectorLabels" -}}
{{- include "messages.selectorLabels" (index . 0) }}
app.kubernetes.io/component: {{ index . 1 }}
{{- end }}

{{/* Object names of the components */}}
{{- define "messages.backend.fullname" -}}{{ printf "%s-backend" (include "messages.fullname" .) | trunc 63 | trimSuffix "-" }}{{- end }}
{{- define "messages.frontend.fullname" -}}{{ printf "%s-frontend" (include "messages.fullname" .) | trunc 63 | trimSuffix "-" }}{{- end }}
{{- define "messages.pymta.fullname" -}}{{ printf "%s-pymta" (include "messages.fullname" .) | trunc 63 | trimSuffix "-" }}{{- end }}
{{- define "messages.mpa.fullname" -}}{{ printf "%s-mpa" (include "messages.fullname" .) | trunc 63 | trimSuffix "-" }}{{- end }}

{{/*
"true" when the chart runs for OpenShift: `openshift: true`, or `auto` on a cluster serving the Route API.
*/}}
{{- define "messages.openshift" -}}
{{- $mode := toString (.Values.openshift | default "false") -}}
{{- if eq $mode "true" -}}
true
{{- else if and (eq $mode "auto") (.Capabilities.APIVersions.Has "route.openshift.io/v1") -}}
true
{{- end -}}
{{- end }}

{{/*
A security context as YAML, or nothing. On OpenShift the user and group IDs are left to the SCC (restricted-v2 assigns them and rejects fixed
ones) and a null context gets the restricted defaults. Elsewhere it is rendered as given.
Requires (list <top level scope> <securityContext>).
*/}}
{{- define "messages.securityContext" -}}
{{- $root := index . 0 -}}
{{- $context := index . 1 -}}
{{- if include "messages.openshift" $root -}}
{{- if $context -}}
{{- toYaml (omit $context "runAsUser" "runAsGroup" "fsGroup" "supplementalGroups") -}}
{{- else -}}
{{- toYaml (dict "allowPrivilegeEscalation" false "capabilities" (dict "drop" (list "ALL")) "runAsNonRoot" true "seccompProfile" (dict "type" "RuntimeDefault")) -}}
{{- end -}}
{{- else if $context -}}
{{- toYaml $context -}}
{{- end -}}
{{- end }}

{{/*
Image reference: repository@digest when a digest is set, repository:tag otherwise (the tag defaults to the appVersion).
Requires (list <top level scope> <image dict>).
*/}}
{{- define "messages.image" -}}
{{- $root := index . 0 -}}
{{- $image := index . 1 -}}
{{- if $image.digest -}}
{{- printf "%s@%s" $image.repository $image.digest -}}
{{- else -}}
{{- printf "%s:%s" $image.repository ($image.tag | default $root.Chart.AppVersion) -}}
{{- end -}}
{{- end }}

{{/*
Environment list from a dictionary: a string is a value, a map is a `valueFrom`.
*/}}
{{- define "messages.env.transformDict" -}}
{{- range $key, $value := . }}
- name: {{ $key | quote }}
{{- if $value | kindIs "map" }}
  valueFrom: {{ $value | toYaml | nindent 4 }}
{{- else }}
  value: {{ $value | quote }}
{{- end }}
{{- end }}
{{- end }}

{{- define "messages.secretRef" -}}
{{- dict "secretKeyRef" (dict "name" (index . 0) "key" (index . 1)) | toYaml -}}
{{- end }}

{{/*
Host names the backend must accept: the public host, the extra ones, and the in-cluster names of the backend and frontend Services
(pymta calls the backend Service, the pods probe each other by name).
*/}}
{{- define "messages.allowedHosts" -}}
{{- $hosts := list -}}
{{- if .Values.host }}{{- $hosts = append $hosts .Values.host }}{{- end -}}
{{- $hosts = concat $hosts (.Values.config.allowedHosts | default list) -}}
{{- range $svc := list (include "messages.backend.fullname" .) (include "messages.frontend.fullname" .) }}
{{- $hosts = concat $hosts (list $svc (printf "%s.%s.svc" $svc $.Release.Namespace) (printf "%s.%s.svc.cluster.local" $svc $.Release.Namespace)) -}}
{{- end }}
{{- join "," (uniq $hosts) -}}
{{- end }}

{{/*
The environment of every pod that runs the backend image (backend, workers, jobs), as a YAML list. Layers, the last one wins:
what the chart derives from the values, `envVars`, then the `envVars` of the component. Requires (list <top level scope> <component envVars>).
*/}}
{{- define "messages.backend.env" -}}
{{- $root := index . 0 -}}
{{- $v := $root.Values -}}
{{- $e := dict -}}
{{- $_ := set $e "DJANGO_SETTINGS_MODULE" "messages.settings" -}}
{{- $_ := set $e "DJANGO_CONFIGURATION" $v.config.configuration -}}
{{- $_ := set $e "DJANGO_ALLOWED_HOSTS" (include "messages.allowedHosts" $root) -}}
{{- $_ := set $e "USE_X_FORWARDED_FOR" "true" -}}
{{- if $v.host }}
{{- $_ := set $e "DJANGO_CSRF_TRUSTED_ORIGINS" (printf "https://%s" $v.host) -}}
{{- $_ := set $e "LOGIN_REDIRECT_URL" (printf "https://%s" $v.host) -}}
{{- $_ := set $e "LOGIN_REDIRECT_URL_FAILURE" (printf "https://%s" $v.host) -}}
{{- $_ := set $e "LOGOUT_REDIRECT_URL" (printf "https://%s" $v.host) -}}
{{- $_ := set $e "OIDC_REDIRECT_ALLOWED_HOSTS" $v.host -}}
{{- end }}
{{- if $v.config.technicalDomain }}{{- $_ := set $e "MESSAGES_TECHNICAL_DOMAIN" $v.config.technicalDomain -}}{{- end }}
{{- if $v.config.maxIncomingEmailSize }}{{- $_ := set $e "MAX_INCOMING_EMAIL_SIZE" (toString $v.config.maxIncomingEmailSize) -}}{{- end }}
{{- /* application secrets */ -}}
{{- with $v.secrets.existingSecret }}
{{- $_ := set $e "DJANGO_SECRET_KEY" (include "messages.secretRef" (list . $v.secrets.keys.djangoSecretKey) | fromYaml) -}}
{{- $_ := set $e "MDA_API_SECRET" (include "messages.secretRef" (list . $v.secrets.keys.mdaApiSecret) | fromYaml) -}}
{{- $_ := set $e "SALT_KEY" (include "messages.secretRef" (list . $v.secrets.keys.saltKey) | fromYaml) -}}
{{- end }}
{{- /* PostgreSQL */ -}}
{{- if $v.database.host }}
{{- $_ := set $e "DB_HOST" $v.database.host -}}
{{- $_ := set $e "DB_PORT" (toString $v.database.port) -}}
{{- $_ := set $e "DB_NAME" $v.database.name -}}
{{- if and $v.database.existingSecret $v.database.userKey }}
{{- $_ := set $e "DB_USER" (include "messages.secretRef" (list $v.database.existingSecret $v.database.userKey) | fromYaml) -}}
{{- else }}
{{- $_ := set $e "DB_USER" $v.database.user -}}
{{- end }}
{{- if $v.database.existingSecret }}
{{- $_ := set $e "DB_PASSWORD" (include "messages.secretRef" (list $v.database.existingSecret $v.database.passwordKey) | fromYaml) -}}
{{- end }}
{{- end }}
{{- /* Redis or Valkey */ -}}
{{- $redis := dict -}}
{{- if $v.redis.existingSecret }}
{{- $redis = include "messages.secretRef" (list $v.redis.existingSecret $v.redis.urlKey) | fromYaml -}}
{{- else if $v.redis.url }}
{{- $redis = $v.redis.url -}}
{{- end }}
{{- /* the Celery broker is the same server unless `celery.broker` names another one (a durable Valkey, with AOF): the cache then keeps only caches and sessions */ -}}
{{- $broker := $redis -}}
{{- $cb := ($v.celery | default dict).broker | default dict -}}
{{- if $cb.existingSecret }}
{{- $broker = include "messages.secretRef" (list $cb.existingSecret ($cb.urlKey | default "url")) | fromYaml -}}
{{- else if $cb.url }}
{{- $broker = $cb.url -}}
{{- end }}
{{- if $redis }}{{- $_ := set $e "REDIS_URL" $redis -}}{{- end }}
{{- if $broker }}{{- $_ := set $e "CELERY_BROKER_URL" $broker -}}{{- end }}
{{- /* OpenSearch */ -}}
{{- if $v.opensearch.enabled }}
{{- if $v.opensearch.existingSecret }}
{{- $_ := set $e "OPENSEARCH_URL" (include "messages.secretRef" (list $v.opensearch.existingSecret $v.opensearch.urlKey) | fromYaml) -}}
{{- else if $v.opensearch.url }}
{{- $_ := set $e "OPENSEARCH_URL" $v.opensearch.url -}}
{{- end }}
{{- if $v.opensearch.caSecret }}{{- $_ := set $e "OPENSEARCH_CA_CERTS" "/etc/opensearch-ca/ca.crt" -}}{{- end }}
{{- if $v.opensearch.indexPrefix }}{{- $_ := set $e "OPENSEARCH_INDEX_PREFIX" $v.opensearch.indexPrefix -}}{{- end }}
{{- else }}
{{- $_ := set $e "OPENSEARCH_INDEX_THREADS" "False" -}}
{{- end }}
{{- /* S3: the media storage and the three message storages */ -}}
{{- $s3 := $v.s3 -}}
{{- if $s3.endpoint }}
{{- $b := $s3.buckets | default dict -}}
{{- $_ := set $e "AWS_S3_ENDPOINT_URL" $s3.endpoint -}}
{{- $_ := set $e "AWS_S3_SIGNATURE_VERSION" $s3.signatureVersion -}}
{{- if $s3.region }}{{- $_ := set $e "AWS_S3_REGION_NAME" $s3.region -}}{{- end }}
{{- if $s3.domainReplace }}{{- $_ := set $e "AWS_S3_DOMAIN_REPLACE" $s3.domainReplace -}}{{- end }}
{{- $_ := set $e "AWS_STORAGE_BUCKET_NAME" ($b.media | default $s3.bucket) -}}
{{- range $name := list "IMPORTS" "BLOBS" "EXPORTS" }}
{{- $_ := set $e (printf "STORAGE_MESSAGE_%s_ENDPOINT_URL" $name) $s3.endpoint -}}
{{- $_ := set $e (printf "STORAGE_MESSAGE_%s_BUCKET_NAME" $name) (index $b (lower $name) | default $s3.bucket) -}}
{{- if $s3.region }}{{- $_ := set $e (printf "STORAGE_MESSAGE_%s_REGION_NAME" $name) $s3.region -}}{{- end }}
{{- end }}
{{- if $s3.existingSecret }}
{{- $access := include "messages.secretRef" (list $s3.existingSecret $s3.accessKeyKey) | fromYaml -}}
{{- $secret := include "messages.secretRef" (list $s3.existingSecret $s3.secretKeyKey) | fromYaml -}}
{{- $_ := set $e "AWS_S3_ACCESS_KEY_ID" $access -}}
{{- $_ := set $e "AWS_S3_SECRET_ACCESS_KEY" $secret -}}
{{- range $name := list "IMPORTS" "BLOBS" "EXPORTS" }}
{{- $_ := set $e (printf "STORAGE_MESSAGE_%s_ACCESS_KEY" $name) $access -}}
{{- $_ := set $e (printf "STORAGE_MESSAGE_%s_SECRET_KEY" $name) $secret -}}
{{- end }}
{{- end }}
{{- end }}
{{- /* OIDC */ -}}
{{- $oidc := $v.oidc | default dict -}}
{{- $preset := $oidc.preset | default "none" -}}
{{- if ne $preset "none" }}
{{- $issuer := required "oidc.issuer is required when oidc.preset is set" ($oidc.issuer | default "" | trimSuffix "/") -}}
{{- $internal := ($oidc.internalIssuer | default $issuer) | trimSuffix "/" -}}
{{- $keys := $oidc.secretKeys | default dict -}}
{{- $_ := set $e "OIDC_RP_SIGN_ALGO" "RS256" -}}
{{- if eq $preset "keycloak" }}
{{- $_ := set $e "OIDC_OP_AUTHORIZATION_ENDPOINT" (printf "%s/protocol/openid-connect/auth" $issuer) -}}
{{- $_ := set $e "OIDC_OP_LOGOUT_ENDPOINT" (printf "%s/protocol/openid-connect/logout" $issuer) -}}
{{- $_ := set $e "OIDC_OP_TOKEN_ENDPOINT" (printf "%s/protocol/openid-connect/token" $internal) -}}
{{- $_ := set $e "OIDC_OP_USER_ENDPOINT" (printf "%s/protocol/openid-connect/userinfo" $internal) -}}
{{- $_ := set $e "OIDC_OP_JWKS_ENDPOINT" (printf "%s/protocol/openid-connect/certs" $internal) -}}
{{- $_ := set $e "OIDC_RP_SCOPES" "openid email profile" -}}
{{- /* Keycloak sends given_name and family_name; the application default is first_name,last_name, which leaves the full name of the user empty */ -}}
{{- $_ := set $e "OIDC_USERINFO_FULLNAME_FIELDS" "given_name,family_name" -}}
{{- /* Single sign-on and global logout inside a Suite (ADR-0022): silent login, and database sessions for the back-channel logout. */ -}}
{{- $silent := true -}}
{{- if hasKey $oidc "silentLogin" }}{{- $silent = $oidc.silentLogin -}}{{- end }}
{{- if $silent }}
{{- $_ := set $e "FRONTEND_SILENT_LOGIN_ENABLED" "True" -}}
{{- end }}
{{- $_ := set $e "SESSION_ENGINE" ($oidc.sessionEngine | default "django.contrib.sessions.backends.cached_db") -}}
{{- /* OIDC_OP_URL is the issuer that the back-channel logout token must carry in `iss`: django-lasuite compares the two strings exactly, so it is the public URL of the realm without a trailing slash, never internalIssuer */ -}}
{{- $_ := set $e "OIDC_OP_URL" $issuer -}}
{{- else if eq $preset "proconnect" }}
{{- $_ := set $e "OIDC_OP_AUTHORIZATION_ENDPOINT" (printf "%s/api/v2/authorize" $issuer) -}}
{{- $_ := set $e "OIDC_OP_LOGOUT_ENDPOINT" (printf "%s/api/v2/session/end" $issuer) -}}
{{- $_ := set $e "OIDC_OP_TOKEN_ENDPOINT" (printf "%s/api/v2/token" $internal) -}}
{{- $_ := set $e "OIDC_OP_USER_ENDPOINT" (printf "%s/api/v2/userinfo" $internal) -}}
{{- $_ := set $e "OIDC_OP_JWKS_ENDPOINT" (printf "%s/api/v2/jwks" $internal) -}}
{{- $_ := set $e "OIDC_RP_SCOPES" "openid email" -}}
{{- $_ := set $e "OIDC_AUTH_REQUEST_EXTRA_PARAMS" "{\"acr_values\": \"eidas1\"}" -}}
{{- else }}
{{- fail (printf "oidc.preset must be keycloak, proconnect or none, not %q" $preset) -}}
{{- end }}
{{- if $oidc.clientId }}
{{- $_ := set $e "OIDC_RP_CLIENT_ID" $oidc.clientId -}}
{{- else if $oidc.existingSecret }}
{{- $_ := set $e "OIDC_RP_CLIENT_ID" (include "messages.secretRef" (list $oidc.existingSecret ($keys.clientId | default "clientId")) | fromYaml) -}}
{{- end }}
{{- if $oidc.existingSecret }}
{{- $_ := set $e "OIDC_RP_CLIENT_SECRET" (include "messages.secretRef" (list $oidc.existingSecret ($keys.clientSecret | default "clientSecret")) | fromYaml) -}}
{{- end }}
{{- end }}
{{- if $oidc.createUser }}{{- $_ := set $e "OIDC_CREATE_USER" "true" -}}{{- end }}
{{- /* outbound mail */ -}}
{{- $relay := $v.smtp.relay -}}
{{- if and (eq $v.smtp.mode "relay") (or $relay.host $relay.existingSecret) }}
{{- $_ := set $e "MTA_OUT_MODE" "relay" -}}
{{- if and $relay.existingSecret $relay.hostKey }}
{{- $_ := set $e "MTA_OUT_RELAY_HOST" (include "messages.secretRef" (list $relay.existingSecret $relay.hostKey) | fromYaml) -}}
{{- else }}
{{- $_ := set $e "MTA_OUT_RELAY_HOST" $relay.host -}}
{{- end }}
{{- if $relay.existingSecret }}
{{- $_ := set $e "MTA_OUT_RELAY_USERNAME" (include "messages.secretRef" (list $relay.existingSecret $relay.usernameKey) | fromYaml) -}}
{{- $_ := set $e "MTA_OUT_RELAY_PASSWORD" (include "messages.secretRef" (list $relay.existingSecret $relay.passwordKey) | fromYaml) -}}
{{- end }}
{{- if $v.smtp.tlsSecurityLevel }}{{- $_ := set $e "MTA_OUT_SMTP_TLS_SECURITY_LEVEL" $v.smtp.tlsSecurityLevel -}}{{- end }}
{{- end }}
{{- /* spam filter */ -}}
{{- if $v.mpa.enabled }}
{{- $_ := set $e "SPAM_CONFIG" (dict "rspamd_url" (printf "http://%s:11333" (include "messages.mpa.fullname" $root)) | toJson) -}}
{{- end }}
{{- /* gunicorn and Python write under $HOME: with an arbitrary UID it is / and read-only */ -}}
{{- if include "messages.openshift" $root }}{{- $_ := set $e "HOME" "/tmp" -}}{{- end }}
{{- range $key, $value := ($v.envVars | default dict) }}{{- $_ := set $e $key $value -}}{{- end }}
{{- range $key, $value := (index . 1 | default dict) }}{{- $_ := set $e $key $value -}}{{- end }}
{{- include "messages.env.transformDict" $e -}}
{{- end }}

{{/*
A pod spec's placement keys. Requires (list <top level scope> <component values>).
*/}}
{{- define "messages.placement" -}}
{{- $c := index . 1 -}}
{{- with $c.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $c.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $c.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $c.topologySpreadConstraints }}
topologySpreadConstraints:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- if $c.priorityClassName }}
priorityClassName: {{ $c.priorityClassName }}
{{- end }}
{{- with $c.serviceAccountName }}
serviceAccountName: {{ . }}
{{- end }}
{{- end }}

{{- define "messages.imagePullSecrets" -}}
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{/*
An HTTP probe, or a TCP one with `tcp: true`. Requires a dict with "probe" (path and the numeric settings) and "port".
*/}}
{{- define "messages.probe" -}}
{{- if .probe.tcp }}
tcpSocket:
  port: {{ .port }}
{{- else }}
httpGet:
  path: {{ .probe.path }}
  port: {{ .port }}
{{- end }}
{{- range $key := list "initialDelaySeconds" "periodSeconds" "timeoutSeconds" "failureThreshold" "successThreshold" }}
{{- if hasKey $.probe $key }}
{{ $key }}: {{ index $.probe $key }}
{{- end }}
{{- end }}
{{- end }}

{{/*
The container of a pod that runs the backend image, for the backend, the workers and the jobs.
Requires a dict with "root", "name", "image" (the image dict), "comp" (component values: securityContext, envFrom, resources, envVars), "args"
or "command" (lists, optional), "ports" (list of port dicts, optional) and "probes" (optional dict with liveness, readiness, startup and the port).
*/}}
{{- define "messages.backend.container" -}}
{{- $root := .root -}}
- name: {{ .name }}
  image: {{ include "messages.image" (list $root .image) | quote }}
  imagePullPolicy: {{ .image.pullPolicy | default "IfNotPresent" }}
  {{- with .command }}
  command:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .args }}
  args:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  env:
    {{- include "messages.backend.env" (list $root .comp.envVars) | nindent 4 }}
  {{- with .comp.envFrom }}
  envFrom:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- $sc := include "messages.securityContext" (list $root .comp.securityContext) }}
  {{- if $sc }}
  securityContext:
    {{- $sc | nindent 4 }}
  {{- end }}
  {{- with .ports }}
  ports:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .probes }}
  {{- $port := .port }}
  {{- with .liveness }}
  livenessProbe:
    {{- include "messages.probe" (dict "probe" . "port" $port) | nindent 4 }}
  {{- end }}
  {{- with .readiness }}
  readinessProbe:
    {{- include "messages.probe" (dict "probe" . "port" $port) | nindent 4 }}
  {{- end }}
  {{- with .startup }}
  startupProbe:
    {{- include "messages.probe" (dict "probe" . "port" $port) | nindent 4 }}
  {{- end }}
  {{- end }}
  {{- with .comp.resources }}
  resources:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  volumeMounts:
    - name: tmp
      mountPath: /tmp
    {{- if and $root.Values.opensearch.enabled $root.Values.opensearch.caSecret }}
    - name: opensearch-ca
      mountPath: /etc/opensearch-ca
      readOnly: true
    {{- end }}
    {{- with $root.Values.backend.extraVolumeMounts }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}

{{/* The volumes the backend container mounts */}}
{{- define "messages.backend.volumes" -}}
- name: tmp
  emptyDir: {}
{{- if and .Values.opensearch.enabled .Values.opensearch.caSecret }}
- name: opensearch-ca
  secret:
    secretName: {{ .Values.opensearch.caSecret }}
    items:
      - key: {{ .Values.opensearch.caKey }}
        path: ca.crt
{{- end }}
{{- with .Values.backend.extraVolumes }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
One OpenShift Route to the `http` port of a Service.
Requires a dict with "root", "name" (suffix of the Route name), "host" (may be empty), "path", "service".
*/}}
{{- define "messages.route" -}}
---
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: {{ printf "%s-%s" (include "messages.fullname" .root) .name | trunc 63 | trimSuffix "-" }}
  namespace: {{ .root.Release.Namespace | quote }}
  labels:
    {{- include "messages.labels" .root | nindent 4 }}
  {{- $annotations := merge (dict) (.root.Values.route.annotations | default dict) }}
  {{- if .root.Values.route.timeout }}
  {{- $_ := set $annotations "haproxy.router.openshift.io/timeout" .root.Values.route.timeout }}
  {{- end }}
  {{- with $annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  {{- if .host }}
  host: {{ .host | quote }}
  {{- end }}
  path: {{ .path | quote }}
  to:
    kind: Service
    name: {{ .service }}
    weight: 100
  port:
    targetPort: http
  {{- with .root.Values.route.tls }}
  tls:
    termination: {{ .termination }}
    {{- if ne .termination "passthrough" }}
    insecureEdgeTerminationPolicy: {{ .insecureEdgeTerminationPolicy }}
    {{- end }}
  {{- end }}
  wildcardPolicy: None
{{- end }}

{{/*
Effective SESSION_ENGINE of the backend image pods: a `envVars` or `backend.envVars` entry wins, then the `keycloak` preset
(`oidc.sessionEngine`), else empty (the application default, cache sessions). Requires top level scope
*/}}
{{- define "messages.sessions.engine" -}}
{{- $oidc := .Values.oidc | default dict -}}
{{- $all := .Values.envVars | default dict -}}
{{- $backend := .Values.backend.envVars | default dict -}}
{{- if hasKey $backend "SESSION_ENGINE" -}}
{{- index $backend "SESSION_ENGINE" -}}
{{- else if hasKey $all "SESSION_ENGINE" -}}
{{- index $all "SESSION_ENGINE" -}}
{{- else if eq ($oidc.preset | default "none") "keycloak" -}}
{{- $oidc.sessionEngine | default "django.contrib.sessions.backends.cached_db" -}}
{{- end -}}
{{- end }}

{{/*
Whether the `clearsessions` CronJob is rendered: the sessions are kept in the database (`db` or `cached_db`) and `backend.clearSessions.enabled` is not false.
Requires top level scope
*/}}
{{- define "messages.sessions.clear" -}}
{{- $engine := include "messages.sessions.engine" . -}}
{{- $c := .Values.backend.clearSessions | default dict -}}
{{- $enabled := true -}}
{{- if hasKey $c "enabled" -}}{{- $enabled = $c.enabled -}}{{- end -}}
{{- if and $enabled (or (eq $engine "django.contrib.sessions.backends.db") (eq $engine "django.contrib.sessions.backends.cached_db")) -}}true{{- end -}}
{{- end }}

{{/*
Name of a CronJob: `<fullName>-<job>`, at most 52 characters (the limit of a CronJob name: the controller adds 11 for the names of its Jobs).
A name that fits is kept as it is. A longer one is cut to 43 characters and gets the first 8 characters of the sha256 of the full name, so that two jobs
whose names only differ after the cut do not collide.
Usage: include "messages.cronjob.name" (dict "fullName" $fullName "job" .name)
*/}}
{{- define "messages.cronjob.name" -}}
{{- $full := printf "%s-%s" .fullName .job -}}
{{- if le (len $full) 52 -}}
{{- $full -}}
{{- else -}}
{{- printf "%s-%s" ($full | trunc 43 | trimSuffix "-") (sha256sum $full | trunc 8) -}}
{{- end -}}
{{- end }}
