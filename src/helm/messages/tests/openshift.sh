#!/usr/bin/env bash
# Checks the chart with `helm template` only (no cluster, no plugin): the `openshift` flag, the pod specs, the environment derived from
# the values, the jobs, the inbound SMTP server. Same format as the Docs and Drive charts.
# Usage: src/helm/messages/tests/openshift.sh        (needs helm 3 and python3 with PyYAML)
set -euo pipefail
chart="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
ok()  { printf 'ok   %s\n' "$1"; }
ko()  { printf 'FAIL %s\n' "$1"; fail=1; }
# count "<description>" "<expected count>" "<pattern>" <helm template args...>
count() { local desc=$1 want=$2 pat=$3; shift 3
  local got; got=$(helm template m "$chart" "$@" | grep -cE "$pat" || true)
  if [ "$got" = "$want" ]; then ok "$desc"; else ko "$desc (want $want, got $got)"; fi; }
fails() { local desc=$1 pat=$2; shift 2
  if out=$(helm template m "$chart" "$@" 2>&1); then ko "$desc (rendered)"; elif grep -qE "$pat" <<<"$out"; then ok "$desc"; else ko "$desc ($out)"; fi; }

base=(--set host=m.example.com --set ingress.enabled=true)
conn=(--set secrets.existingSecret=app --set database.host=pg --set database.existingSecret=pg-app --set redis.url=redis://v:6379
      --set opensearch.url=https://os:9200 --set s3.endpoint=https://s3.example.com --set s3.region=r --set s3.bucket=b --set s3.existingSecret=s3)

# openshift=false: an Ingress, no Route, no security context unless given
count "false: Ingress rendered"                 1 '^kind: Ingress$' --set openshift=false "${base[@]}"
count "false: no Route"                         0 '^kind: Route$'   --set openshift=false "${base[@]}"
count "false: no securityContext but the one of pymta" 1 'securityContext:' --set openshift=false
count "false: no HOME"                          0 'name: "HOME"'    --set openshift=false
count "false: no trusted proxy for Caddy"       0 'MESSAGES_FRONTEND_TRUSTED_PROXIES' --set openshift=false
count "false: a fixed UID is kept (backend and its two jobs)" 3 'runAsUser: 1000$' --set openshift=false --set backend.securityContext.runAsUser=1000
# openshift=true
count "true: no Ingress"                        0 '^kind: Ingress$' --set openshift=true "${base[@]}"
count "true: one Route to the frontend"         1 '^kind: Route$'   --set openshift=true "${base[@]}"
count "true: no Route without ingress.enabled" 0 '^kind: Route$'   --set openshift=true --set host=m.example.com
count "true: no TLS Secret needed"              0 'secretName: .*tls' --set openshift=true "${base[@]}"
count "true: no fixed user or group"            0 'runAsUser|runAsGroup|fsGroup' --set openshift=true --set backend.securityContext.runAsUser=1000 --set frontend.securityContext.runAsGroup=1000
count "true: restricted defaults on every container" 13 'runAsNonRoot: true' --set openshift=true --set mpa.enabled=true
count "true: HOME=/tmp on the pods of the backend image" 8 'name: "HOME"' --set openshift=true
count "true: Caddy trusts the private ranges"   1 'private_ranges' --set openshift=true
count "true: a given trusted proxy wins"        1 '10.1.0.0/16' --set openshift=true --set frontend.trustedProxies=10.1.0.0/16
count "auto: false without the Route API"       0 '^kind: Route$'   "${base[@]}"

# every pod spec: placement, service account, pull secrets; image by digest
full=(--set backend.priorityClassName=high --set frontend.priorityClassName=high --set workers.priorityClassName=high --set pymta.priorityClassName=high
      --set backend.serviceAccountName=sa --set frontend.serviceAccountName=sa --set workers.serviceAccountName=sa --set pymta.serviceAccountName=sa)
pods=$(helm template m "$chart" "${full[@]}" | grep -cE '^ +containers:$' || true)
got=$(helm template m "$chart" "${full[@]}" | grep -cE 'priorityClassName: high' || true)
if [ "$pods" = 9 ] && [ "$got" = "$pods" ]; then ok "placement: priorityClassName on all $pods pod specs"; else ko "placement: priorityClassName on $got of $pods pod specs"; fi
count "beat: the wait for the migrations can be turned off" 0 'wait-for-migrations' --set workers.beat.waitForMigrations.enabled=false
count "beat: the wait for the migrations is on by default"   1 '^ +- name: wait-for-migrations$'
count "beat: the wait uses the resources of the beat" 2 'memory: 123Mi' --set workers.beat.resources.limits.memory=123Mi
count "image: a digest replaces the tag"        1 'messages-backend@sha256:abc' --set backend.image.digest=sha256:abc --set jobs.migrate.enabled=false --set jobs.searchIndex.enabled=false --set workers.beat.enabled=false --set workers.pools=null

# the pods
python3 - "$chart" <<'PY' && ok "pods: selectors, beat, workers, jobs, probes" || ko "pods: selectors, beat, workers, jobs, probes"
import subprocess, sys, yaml
docs = [d for d in yaml.safe_load_all(subprocess.check_output(["helm", "template", "m", sys.argv[1], "--set", "host=m.example.com"], text=True)) if d]
by = lambda kind: [d for d in docs if d["kind"] == kind]
deps = {d["metadata"]["name"]: d for d in by("Deployment")}
errs = []
beat = deps["m-messages-worker-beat"]
if beat["spec"]["replicas"] != 1 or beat["spec"]["strategy"]["type"] != "Recreate": errs.append("beat must be one replica, Recreate")
cmd = lambda d: d["spec"]["template"]["spec"]["containers"][0]["command"]
if "--disable-scheduler" in cmd(beat): errs.append("beat must keep the scheduler")
for name, d in deps.items():
    if "worker-" in name and "beat" not in name and "--disable-scheduler" not in cmd(d): errs.append(name + " must disable the scheduler")
# the beat waits for the migrations (its scheduler dies on a missing table), the worker pools do not; it runs as the beat does
spec = lambda d: d["spec"]["template"]["spec"]
inits = spec(beat).get("initContainers", [])
if [c["name"] for c in inits] != ["wait-for-migrations"]: errs.append("the beat must have the wait-for-migrations init container")
else:
    c, b = inits[0], spec(beat)["containers"][0]
    if "migrate --check" not in c["command"][2]: errs.append("the init container must run migrate --check")
    if "while" not in c["command"][2] or "exit 1" not in c["command"][2]: errs.append("the wait must be bounded")
    for key in ("image", "env", "securityContext", "volumeMounts"):
        if c.get(key) != b.get(key): errs.append("the init container must share " + key + " with the beat")
for name, d in deps.items():
    if "beat" not in name and spec(d).get("initContainers"): errs.append(name + " must not have an init container")
# no Service and no PodDisruptionBudget selects a Job pod (the Docs D11 lesson)
for job in by("Job"):
    labels = job["spec"]["template"]["metadata"]["labels"]
    for sel in [s["spec"]["selector"] for s in by("Service")] + [p["spec"]["selector"]["matchLabels"] for p in by("PodDisruptionBudget")]:
        if all(labels.get(k) == v for k, v in sel.items()): errs.append(job["metadata"]["name"] + " pods match a selector " + str(sel))
    if job["spec"]["template"]["spec"]["restartPolicy"] != "Never": errs.append("job restart policy")
# every Service selects one Deployment's pods
for s in by("Service"):
    if not any(all(d["spec"]["template"]["metadata"]["labels"].get(k) == v for k, v in s["spec"]["selector"].items()) for d in deps.values()): errs.append(s["metadata"]["name"] + " selects nothing")
# probes on the web pods
for n in ("m-messages-backend", "m-messages-frontend"):
    c = deps[n]["spec"]["template"]["spec"]["containers"][0]
    if "livenessProbe" not in c or "readinessProbe" not in c: errs.append(n + " probes")
# the database check of the backend must not be its liveness probe
bc = deps["m-messages-backend"]["spec"]["template"]["spec"]["containers"][0]
if "tcpSocket" not in bc["livenessProbe"] or bc["readinessProbe"]["httpGet"]["path"] != "/__heartbeat__/": errs.append("backend liveness is TCP, readiness is /__heartbeat__/")
print("\n".join(errs), file=sys.stderr)
sys.exit(1 if errs else 0)
PY

# every volume source is rendered as given, in every pod spec that takes extra volumes (the backend image pods share backend.extraVolumes)
vols='[{"name":"v-secret","secret":{"secretName":"s"}},{"name":"v-cm","configMap":{"name":"c"}},{"name":"v-empty","emptyDir":{}},{"name":"v-pvc","persistentVolumeClaim":{"claimName":"p"}}]'
python3 - "$chart" "$vols" <<'PY' && ok "volumes: secret, configMap, emptyDir and claim sources reach every pod spec" || ko "volumes: a volume source is lost in a pod spec"
import json, subprocess, sys, yaml
chart, vols = sys.argv[1], sys.argv[2]
args = ["helm", "template", "m", chart, "--set", "mpa.enabled=true", "--set", "pymta.tls.enabled=true", "--set", "pymta.hostname=mx.e", "--set-json", "pymta.tls.issuerRef={\"name\":\"i\"}"]
for comp in ("backend", "frontend", "pymta", "mpa"): args += ["--set-json", f"{comp}.extraVolumes={vols}"]
docs = [d for d in yaml.safe_load_all(subprocess.check_output(args, text=True)) if d]
want = {v["name"]: {k: x for k, x in v.items() if k != "name"} for v in json.loads(vols)}
errs, seen = [], 0
for d in docs:
    if d["kind"] not in ("Deployment", "Job") or d["metadata"]["name"].endswith(("-valkey", "-unbound")): continue
    spec = d["spec"]["template"]["spec"]; seen += 1
    have = {v["name"]: {k: x for k, x in v.items() if k != "name"} for v in spec.get("volumes", [])}
    for n, v in want.items():
        if have.get(n) != v: errs.append(f"{d['metadata']['name']} {n}: {have.get(n)}")
print(seen, "pod specs;", "; ".join(errs) or "all as given", file=sys.stderr)
sys.exit(1 if errs or seen < 9 else 0)
PY
# the Celery broker: the redis URL by default, a server of its own when asked
helm template m "$chart" --set redis.url=redis://cache:6379 | grep -A1 -E 'name: "(REDIS_URL|CELERY_BROKER_URL)"' | grep -c 'redis://cache:6379' | grep -qx 16 \
  && ok "broker: by default the same server as the cache, on every pod of the backend image" || ko "broker: by default the same server as the cache"
count "broker: a URL of its own"                8 'value: "redis://durable:6379"' --set redis.url=redis://cache:6379 --set celery.broker.url=redis://durable:6379
count "broker: the cache URL is kept"           8 'value: "redis://cache:6379"' --set redis.url=redis://cache:6379 --set celery.broker.url=redis://durable:6379
count "broker: a Secret of its own"             8 'name: broker$' --set redis.url=redis://cache:6379 --set celery.broker.existingSecret=broker
count "broker: no broker without any URL"       0 'CELERY_BROKER_URL'
count "broker: a broker alone is enough"       8 'CELERY_BROKER_URL' --set celery.broker.url=redis://durable:6379
# the environment derived from the values
count "env: the application secrets come from the Secret" 3 'name: app$' "${conn[@]}" --set pymta.enabled=false --set workers.pools=null --set workers.beat.enabled=false --set jobs.migrate.enabled=false --set jobs.searchIndex.enabled=false --set frontend.replicas=0
count "env: no index prefix by default"         0 'OPENSEARCH_INDEX_PREFIX'
count "env: the index prefix reaches every pod of the backend image" 8 'OPENSEARCH_INDEX_PREFIX' --set opensearch.indexPrefix=t1_
count "env: search off removes the index job"   0 'search-index$' --set opensearch.enabled=false
count "env: search off sets the switch"         7 'OPENSEARCH_INDEX_THREADS' --set opensearch.enabled=false
count "env: the CA of the cluster is mounted"   7 'path: ca.crt' --set opensearch.caSecret=os-ca
count "env: no CA mount when the search is off"   0 'path: ca.crt' --set opensearch.caSecret=os-ca --set opensearch.enabled=false
count "env: the CA private key is not mounted"  0 'ca.key' --set opensearch.caSecret=os-ca
count "env: one bucket serves the three message storages" 72 'STORAGE_MESSAGE_(IMPORTS|BLOBS|EXPORTS)_(BUCKET_NAME|ENDPOINT_URL|ACCESS_KEY)' "${conn[@]}"
count "env: a bucket per storage can differ"    8 'value: "imp"' --set s3.endpoint=https://s3 --set s3.bucket=b --set s3.buckets.imports=imp
count "env: the allowed hosts hold the Service names" 8 'm-messages-backend.default.svc.cluster.local' --set host=m.example.com
count "env: the global envVars win over the derived ones" 8 'value: "Staging"' --set envVars.DJANGO_CONFIGURATION=Staging
count "env: component envVars win over the global ones" 1 'value: "only-backend"' --set envVars.X=g --set backend.envVars.X=only-backend --set jobs.migrate.enabled=false --set jobs.searchIndex.enabled=false --set workers.pools=null --set workers.beat.enabled=false
oidc=(--set oidc.preset=keycloak --set oidc.issuer=https://kc/realms/r --set oidc.internalIssuer=http://kc/realms/r --set oidc.clientId=m --set oidc.existingSecret=oidc)
count "oidc: browser endpoints use the issuer"  9 'value: "https://kc/realms/r/protocol/openid-connect/auth"' "${oidc[@]}"
count "oidc: server endpoints use the internal issuer" 9 'value: "http://kc/realms/r/protocol/openid-connect/token"' "${oidc[@]}"
count "oidc: first login creates the user"      9 'OIDC_CREATE_USER' "${oidc[@]}"
count "oidc: keycloak sends the name claims it uses" 9 'value: "given_name,family_name"' "${oidc[@]}"
count "oidc: an envVars entry replaces the name claims" 9 'value: "first_name,last_name"' "${oidc[@]}" --set envVars.OIDC_USERINFO_FULLNAME_FIELDS=first_name\\,last_name
count "oidc: proconnect leaves the name claims to the application" 0 'OIDC_USERINFO_FULLNAME_FIELDS' --set oidc.preset=proconnect --set oidc.issuer=https://pc
count "oidc: proconnect asks eidas1"            8 'eidas1' --set oidc.preset=proconnect --set oidc.issuer=https://pc
# single sign-on and global logout (ADR-0022): silent login and database sessions with the keycloak preset (8 pods run the backend image, 9 with the clearsessions CronJob)
count "sso keycloak: silent login on"           9 'FRONTEND_SILENT_LOGIN_ENABLED' "${oidc[@]}"
count "sso keycloak: database sessions"         9 'value: "django.contrib.sessions.backends.cached_db"' "${oidc[@]}"
count "sso keycloak: silentLogin=false renders nothing" 0 'FRONTEND_SILENT_LOGIN_ENABLED' "${oidc[@]}" --set oidc.silentLogin=false
count "sso keycloak: silentLogin=false keeps the sessions" 9 'SESSION_ENGINE' "${oidc[@]}" --set oidc.silentLogin=false
count "sso keycloak: sessionEngine replaces the default" 8 'value: "django.contrib.sessions.backends.cache"' "${oidc[@]}" --set oidc.sessionEngine=django.contrib.sessions.backends.cache
count "sso keycloak: an envVars entry replaces the engine" 8 'value: "my.Engine"' "${oidc[@]}" --set envVars.SESSION_ENGINE=my.Engine
count "sso keycloak: and the default engine is not rendered" 0 'cached_db' "${oidc[@]}" --set envVars.SESSION_ENGINE=my.Engine
count "sso keycloak: an envVars entry replaces silent login" 9 'value: "False"' "${oidc[@]}" --set-string envVars.FRONTEND_SILENT_LOGIN_ENABLED=False
count "sso proconnect: neither setting"         0 'FRONTEND_SILENT_LOGIN_ENABLED|SESSION_ENGINE' --set oidc.preset=proconnect --set oidc.issuer=https://pc
count "sso none: neither setting"               0 'FRONTEND_SILENT_LOGIN_ENABLED|SESSION_ENGINE'
# the back-channel logout compares the iss of the logout token with OIDC_OP_URL, exactly (django-lasuite)
count "logout keycloak: OIDC_OP_URL is set"            9 'name: "OIDC_OP_URL"' "${oidc[@]}"
count "logout keycloak: OIDC_OP_URL is the issuer"     9 'value: "https://kc/realms/r"$' "${oidc[@]}"
count "logout keycloak: a trailing slash is dropped"   9 'value: "https://kc/realms/r"$' "${oidc[@]}" --set oidc.issuer=https://kc/realms/r/
count "logout keycloak: not the internal issuer"       9 'value: "https://kc/realms/r"$' "${oidc[@]}" --set oidc.internalIssuer=http://kc.internal/realms/r
count "logout keycloak: an envVars entry wins"         9 'value: "https://other.example.com/realms/x"' "${oidc[@]}" --set envVars.OIDC_OP_URL=https://other.example.com/realms/x
count "logout keycloak: and the issuer is not rendered" 0 'value: "https://kc/realms/r"$' "${oidc[@]}" --set envVars.OIDC_OP_URL=https://other.example.com/realms/x
count "logout proconnect: no OIDC_OP_URL"              0 'OIDC_OP_URL' --set oidc.preset=proconnect --set oidc.issuer=https://pc
count "logout none: no OIDC_OP_URL"                    0 'OIDC_OP_URL'
# the clearsessions CronJob (WP-0013 C4): only when the sessions are in the database
cs=(--show-only templates/clearsessions.yaml)
count "clearsessions: a CronJob with the keycloak preset"   1 '^kind: CronJob$' "${oidc[@]}" "${cs[@]}"
count "clearsessions: it runs manage.py clearsessions"      1 '^ +- clearsessions$' "${oidc[@]}" "${cs[@]}"
count "clearsessions: default schedule"                     1 'schedule: "17 3 \* \* \*"' "${oidc[@]}" "${cs[@]}"
count "clearsessions: schedule value"                       1 'schedule: "5 1 \* \* \*"' "${oidc[@]}" "${cs[@]}" --set backend.clearSessions.schedule="5 1 * * *"
count "clearsessions: carries the database engine"          1 'value: "django.contrib.sessions.backends.cached_db"' "${oidc[@]}" "${cs[@]}"
count "clearsessions: none with cache sessions"             0 '^kind: CronJob$' "${oidc[@]}" --set oidc.sessionEngine=django.contrib.sessions.backends.cache
count "clearsessions: none when turned off"                 0 '^kind: CronJob$' "${oidc[@]}" --set backend.clearSessions.enabled=false
count "clearsessions: none without the preset"              0 '^kind: CronJob$'
count "clearsessions: an envVars engine in the database"    1 '^kind: CronJob$' --set envVars.SESSION_ENGINE=django.contrib.sessions.backends.db "${cs[@]}"
count "clearsessions: a backend.envVars engine in the cache wins" 0 '^kind: CronJob$' "${oidc[@]}" --set backend.envVars.SESSION_ENGINE=django.contrib.sessions.backends.cache
fails "oidc: a preset needs the issuer"         'oidc.issuer is required' --set oidc.preset=keycloak
fails "oidc: an unknown preset is refused"      'must be keycloak, proconnect or none' --set oidc.preset=nope --set oidc.issuer=x
count "smtp: the relay is configured"           8 'MTA_OUT_RELAY_HOST' --set smtp.relay.host=smtp.example.com:587
count "smtp: the relay host can come from the Secret" 8 'key: host$' --set smtp.relay.existingSecret=relay --set smtp.relay.hostKey=host
count "smtp: the relay credentials come from the Secret" 24 'name: relay$' --set smtp.relay.existingSecret=relay --set smtp.relay.hostKey=host
count "smtp: the TLS level is set"              8 'value: "secure"' --set smtp.relay.host=h:587 --set smtp.tlsSecurityLevel=secure
count "smtp: no relay without settings"         0 'MTA_OUT' 

# the inbound SMTP server
count "pymta: a LoadBalancer with the client address kept" 1 'externalTrafficPolicy: Local'
count "pymta: the Service of the SMTP port"     1 'port: 25$'
count "pymta: the metrics are not on the LoadBalancer" 1 '^  name: m-messages-pymta-metrics$'
count "pymta: calls the backend Service"        1 'value: "http://m-messages-backend:80/api/v1.0/"'
count "pymta: not rendered when disabled"       0 'pymta' --set pymta.enabled=false
count "pymta: read-only root filesystem"        1 'readOnlyRootFilesystem: true'
count "pymta: a ClusterIP when asked"           0 'externalTrafficPolicy' --set pymta.service.type=ClusterIP
count "pymta: the certificate from cert-manager" 1 '^kind: Certificate$' --set pymta.tls.enabled=true --set pymta.hostname=mx.example.com --set pymta.tls.issuerRef.name=ci
count "pymta: the certificate and key are separate files" 2 '/etc/pymta-tls/tls\.(crt|key)' --set pymta.tls.enabled=true --set pymta.hostname=mx.example.com --set pymta.tls.issuerRef.name=ci
count "pymta: a renewal rolls the pods"         1 'messages.startx.fr/tls-secret' --set pymta.tls.enabled=true --set pymta.hostname=mx.example.com --set pymta.tls.issuerRef.name=ci
fails "pymta: a certificate needs an issuer"    'issuerRef is required' --set pymta.tls.enabled=true --set pymta.hostname=mx.example.com
count "pymta: the same size limit as the backend" 2 'MAX_INCOMING_EMAIL_SIZE' --set config.maxIncomingEmailSize=36700160 --set pymta.enabled=true --set workers.pools=null --set workers.beat.enabled=false --set jobs.migrate.enabled=false --set jobs.searchIndex.enabled=false

# the spam filter
count "mpa: off by default"                     0 'rspamd'
mpa=(--set mpa.enabled=true)
count "mpa: rspamd, its Valkey and its resolver"  5 '^  name: m-messages-mpa-(valkey|unbound)$' "${mpa[@]}"
count "mpa: rspamd listens on all addresses"    1 'bind_socket = "\*:11333";' "${mpa[@]}"
count "mpa: the state goes to its own Valkey"   1 'servers = "m-messages-mpa-valkey:6379";' "${mpa[@]}"
count "mpa: the DNS lists go to its own resolver" 1 'nameserver = \["m-messages-mpa-unbound:53"\];' "${mpa[@]}"
count "mpa: no Valkey when switched off"        0 'm-messages-mpa-valkey:6379' "${mpa[@]}" --set mpa.valkey.enabled=false
count "mpa: no resolver when switched off"      0 'nameserver' "${mpa[@]}" --set mpa.unbound.enabled=false
count "mpa: a file of mpa.config replaces the chart's" 1 'level = "debug";' "${mpa[@]}" --set-json 'mpa.config={"logging.inc":"level = \"debug\";\n"}'
count "mpa: greylisting is off"                 1 'enabled = false;' "${mpa[@]}"
count "mpa: a change of configuration rolls the pod" 1 'checksum/config:' "${mpa[@]}"
count "mpa: the root filesystem is read only"   3 'readOnlyRootFilesystem: true' "${mpa[@]}" --set pymta.enabled=false
count "mpa: the volumes rspamd writes to"       3 'mountPath: /(var/lib/rspamd|run/rspamd|etc/rspamd/local.d)\}' "${mpa[@]}" --set mpa.valkey.enabled=false --set mpa.unbound.enabled=false
count "mpa: the backend knows its address"      8 'rspamd_url' --set mpa.enabled=true --set mpa.image.tag=3.12
# the monitor
count "monitor: one ServiceMonitor on the metrics Service" 1 '^kind: ServiceMonitor$' --set serviceMonitor.enabled=true
# the CronJob name: at most 52 characters (the limit of a CronJob name), kept as it is when it fits
longrelease=ctl-messages-release-name-for-the-length-test
cjname() { helm template "$1" "$chart" "${oidc[@]}" --show-only templates/clearsessions.yaml | grep -E '^  name: ' | head -1 | sed 's/^  name: //'; }
long=$(cjname "$longrelease")
if [ "${#long}" -ge 1 ] && [ "${#long}" -le 52 ]; then ok "clearsessions: the CronJob name of a long release has ${#long} characters (at most 52)"; else ko "clearsessions: CronJob name '$long' (${#long} characters)"; fi
if [ "$(cjname m)" = "m-messages-backend-clearsessions" ]; then ok "clearsessions: a name that fits is kept"; else ko "clearsessions: the short name is $(cjname m)"; fi

exit $fail
