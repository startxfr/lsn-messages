# Messages Helm chart

Installs La Suite territoriale Messages: the web application (Caddy and the single page application), the Django backend, the Celery beat and worker pools, the inbound SMTP server
(pymta) and, as an option, an rspamd spam filter. PostgreSQL, Redis or Valkey, OpenSearch, S3 object storage and an OIDC provider are **not** installed by this chart: it takes their
connection details from plain values or from existing Secrets.

```bash
helm upgrade --install messages oci://quay.io/startx_lsn/charts/messages --version 0.1.0-startx.2 -n messages -f my-values.yaml
```

The tests are `helm template` checks, no cluster needed: `tests/openshift.sh` (needs `helm` and Python with PyYAML).

## Where a value goes: `envVars` is per pod type

A pod only reads **its own** environment. The backend, the Celery workers (the beat and every pool) and the Jobs run the same image, so they share one list; pymta and the frontend have their own.

| You set | It reaches |
|---|---|
| `envVars` (top level) | **every pod of the backend image**: the backend, the beat, all the worker pools, the migrate, search-index and superuser Jobs |
| `backend.envVars` | the backend Deployment only |
| `workers.envVars` | the beat and the worker pools only |
| `pymta.envVars` | pymta only |
| `frontend.envVars` | the frontend (Caddy) only |
| `mpa.envVars` | rspamd only |

For a value that the backend **and** the workers need (a database password, `DJANGO_SECRET_KEY`, `SALT_KEY`, the OIDC client secret, the S3 keys), put it in the top-level `envVars`, not in `backend.envVars`: a worker that does
not get the database password cannot connect, and the failure shows only in its logs. This differs from the Docs chart, where people expect `backend.envVars` to reach the workers. The `MDA_API_SECRET`
is shared with pymta, which cannot read the top level one: give it to pymta in `pymta.envVars` too, or use `secrets.existingSecret`, which the chart wires into both. Layers, the last one wins: what the chart derives
from the structured blocks (`database`, `redis`, `opensearch`, `s3`, `oidc`, `smtp`), then `envVars`, then the component's own.

A value is a string, or a `valueFrom` map (`secretKeyRef`, `configMapKeyRef`).

## Structured blocks (the usual way)

| Block | What it sets |
|---|---|
| `host` | the public host name: allowed hosts, CSRF origin, redirect URLs, the Route or Ingress |
| `secrets.existingSecret` | `DJANGO_SECRET_KEY`, `MDA_API_SECRET` (backend, workers, jobs and pymta) and `SALT_KEY`, from one Secret |
| `database` | `DB_*`, the password from `database.existingSecret` |
| `redis`, `celery.broker` | the cache and sessions URL; the Celery broker, which is the same server unless `celery.broker` names a durable Valkey |
| `opensearch` | `OPENSEARCH_URL`, the CA (only `ca.crt` of the Secret is mounted), `indexPrefix` (`OPENSEARCH_INDEX_PREFIX`, needs a backend image that has it) |
| `s3` | the four storages (media, imports, blobs, exports) on one bucket, or `s3.buckets` for one each |
| `oidc` | `preset: keycloak|proconnect|none`, `issuer`, `internalIssuer` for the calls the backend makes itself; the `keycloak` preset also sets `OIDC_USERINFO_FULLNAME_FIELDS=given_name,family_name` (the application default `first_name,last_name` leaves the name empty) |
| `smtp` | the outbound relay: `host:port`, user name and password from one Secret, `tlsSecurityLevel` |
| `pymta` | the inbound SMTP server: a `LoadBalancer` Service with `externalTrafficPolicy: Local`, a cert-manager certificate, `hostname` |

## OpenShift

`openshift: auto|true|false` (`auto` is on when the cluster serves `route.openshift.io/v1`). On: a Route in place of the Ingress (set `ingress.enabled` and `host`), no fixed user or group ID,
restricted security contexts by default, `HOME=/tmp` and Caddy trusting the private ranges. The default restricted-v2 SCC is enough: nothing here needs a SCC of its own.

## Things to know

- **No bucket or CORS job.** The chart never creates the bucket: create it with CORS `PUT` and `ExposeHeaders: ETag` for the application origin (the browser uploads imports straight to S3).
- **`SALT_KEY` encrypts the DKIM keys stored in PostgreSQL.** The chart never generates it: a Helm upgrade must not change it, and losing it loses the keys.
- **The pymta certificate is read once, at start.** After a renewal by cert-manager, pymta keeps the old one until it restarts. The chart puts a hash of the certificate in a pod annotation when it can read the Secret (`helm upgrade`), so the next upgrade rolls the pods; a renewal alone does not. Use a reloader, or restart the Deployment, if you cannot wait for the next upgrade.
  `lookup` returns nothing when the chart is rendered without cluster access (`helm template`, a GitOps tool, an operator's own engine): the annotation then stays the name of the Secret and a renewal is not followed. Whoever renders the chart that way must own the rollout after a renewal (a reloader, or a hash of its own), and the same release must never be rendered both with and without cluster access, or the annotation changes back and forth.
- **Single sign-on and logout inside a Suite (`oidc.preset: keycloak`).** The preset turns on silent login (`oidc.silentLogin`, `FRONTEND_SILENT_LOGIN_ENABLED=True`) and database-backed sessions (`oidc.sessionEngine`, `SESSION_ENGINE=django.contrib.sessions.backends.cached_db`), which the OIDC back-channel logout needs. The engine needs a backend image that reads `SESSION_ENGINE` (the STARTX image of `lsn-messages`; the upstream image up to 0.10.0 ignores it), and a daily `manage.py clearsessions` keeps the session table small (the CronJob of C4). Switching the engine signs the current users out once. An `envVars` entry wins over both values, and `OIDC_OP_URL` is set to `oidc.issuer` (trailing slash dropped): the back-channel logout compares it exactly with the `iss` of the logout token, so it must be the public URL that Keycloak puts in `iss`. An `envVars` entry wins over each of them.
- **The beat waits for the migrations.** The scheduler reads its schedule from the database: started before the `migrate` Job (a first install starts everything at once), it dies on the first query while the worker around it stays Ready, and no periodic task runs (no reindex, no retry). The beat Deployment has an init container, `wait-for-migrations`, that runs `manage.py migrate --check` every `workers.beat.waitForMigrations.intervalSeconds` (5) up to `attempts` (120) times, one log line per try, then fails and is restarted by the kubelet. It shares the image, environment, volumes, security context and resources of the beat. Turn it off with `workers.beat.waitForMigrations.enabled=false` when the schema is always migrated before the chart is installed.
- **Inbound mail on port 25** needs a Service that is reachable from the Internet with the client address kept (`externalTrafficPolicy: Local`, no PROXY protocol). The pymta port is 2525 in the pod.
- **The backend has no load balancer endpoint:** `/__heartbeat__/` checks the database, so it is the readiness and startup probe, and the liveness probe is a TCP one.
- **Jobs cannot be upgraded in place** (their pod template is immutable): delete the previous Jobs of the release before a `helm upgrade`, or let the operator or Argo CD replace them.
- `extraVolumes` and `extraVolumeMounts` exist on the backend (shared by the workers and the Jobs), the frontend, pymta and rspamd; any volume source is rendered as given.
