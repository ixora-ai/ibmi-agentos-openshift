# OpenShift Deployment

Kustomize manifests for the IBM i AgentOS on OpenShift: the AgentOS API, the IBM i MCP
server, and a Postgres + pgvector database, in one namespace.

## What gets deployed

| Component | Image | Exposed |
|---|---|---|
| `agent-os-api` | built in-cluster from this repo's GitHub `main` (BuildConfig → ImageStream) | Route (TLS edge), gated by `OS_SECURITY_KEY` |
| `ibmi-mcp-server` | pulled: `ghcr.io/ibm/ibmi-mcp-server` at the tag pinned by `images:` in `ibmi-mcp-server/kustomization.yaml` (amd64 / arm64 / ppc64le) | internal Service only — no Route |
| `pgvector` | built in-cluster from [`pgvector/`](../../pgvector/) (Postgres 17 + pgvector; builds on any arch) | internal Service only, 10Gi PVC |

The API and pgvector Deployments carry ImageStreamTag triggers, so a finished build rolls
its pods. The MCP server is a pinned published image: the tag is the `images:` entry in
[`ibmi-mcp-server/kustomization.yaml`](ibmi-mcp-server/kustomization.yaml) — edit `newTag`
(or `kustomize edit set image ghcr.io/ibm/ibmi-mcp-server:<tag>` from that directory) to
upgrade. All three component `.env` files are generated as **Secrets**.

**Build flag.** The MCP tools ConfigMap reads the repo-root `tools/*.yaml` directly (one
source of truth, nothing copied), which is outside the kustomization directory, so every
build needs `--load-restrictor LoadRestrictionsNone`. Without it kustomize stops with
`is not in or below …` — a loud failure, never a stale deploy.

One IBM i identity: every agent run, for every caller, uses the `DB2i_*` profile from the
MCP server's `.env`. Make it a dedicated, least-privilege service profile.

## Prerequisites

1. OpenShift cluster access and the `oc` CLI
2. Kustomize (`kustomize version`)
3. The cluster's internal image registry enabled — a cluster-admin step, see
   [the Red Hat docs](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/registry/setting-up-and-configuring-the-registry).
   The API and pgvector builds push to it.
4. Cluster egress to `ghcr.io` (the MCP image) and `github.com` (source for the builds)

## Deploy

Run the commands below from the **project root directory**.

### 1. Configure the three env files

```bash
cp deployment/openshift/ibmi-mcp-server/.env.example              deployment/openshift/ibmi-mcp-server/.env
cp deployment/openshift/ibmi-agent-infra/agent-os-api/.env.example deployment/openshift/ibmi-agent-infra/agent-os-api/.env
cp deployment/openshift/ibmi-agent-infra/pgvector/.env.example     deployment/openshift/ibmi-agent-infra/pgvector/.env
```

Edit each in your editor:

| File | Set |
|---|---|
| `ibmi-mcp-server/.env` | `DB2i_HOST`, `DB2i_USER`, `DB2i_PASS` — the IBM i service profile. Leave the `MCP_*` network-posture lines as shipped. |
| `agent-os-api/.env` | A model provider key. `OS_SECURITY_KEY` — generate it with `openssl rand -hex 32`; this is the admin bearer token for the API route and `/mcp`. `DB_PASS`. |
| `pgvector/.env` | `POSTGRES_PASSWORD` — the same value as the API's `DB_PASS`. |

The tool YAMLs the in-cluster MCP server loads are the repo-root `tools/*.yaml`, read
directly by the `tools-config` generator in `ibmi-mcp-server/kustomization.yaml`. Validate
after changing them; a **new** YAML file must also be added to that generator's `files:`
list (kustomize takes files, not globs):

```bash
uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/
```

The MCP server version is the `images:` pin in `ibmi-mcp-server/kustomization.yaml`; leave
it unless you mean to upgrade.

### 2. Set your namespace

Substitute `<NAMESPACE_PLACEHOLDER>` in every `kustomization.yaml` that carries it (the
root, `agent-os-api`, and `pgvector` — their in-cluster image references need it at build
time), then point `oc` at the project:

```bash
find deployment/openshift -name kustomization.yaml \
  -exec sed -i 's/<NAMESPACE_PLACEHOLDER>/<your_namespace>/g' {} +

oc project <your_namespace>
```

### 3. Deploy with Kustomize

```bash
cd deployment/openshift
kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -
```

The flag is required (see *Build flag* above).

### 4. Watch the two builds

Builds can take a while on a busy cluster — keep polling, don't declare failure early.
The MCP server pulls its image and has no build.

```bash
oc logs -f bc/agent-os-api
oc logs -f bc/pgvector
```

### 5. Verify it's live

Readiness comes from the cluster — `oc rollout status` waits on each readiness probe:

```bash
oc rollout status deployment/pgvector --timeout=300s
oc rollout status deployment/ibmi-mcp-server --timeout=300s
oc rollout status deployment/agent-os-api --timeout=300s
oc get pods    # everything Running/Ready
```

Then one agent end to end — answered from your IBM i, over the route, with the admin key.
Take the key from the API `.env` you edited (it is never printed here):

```bash
API_ROUTE=$(oc get route agent-os-api -o jsonpath='{.spec.host}')
OS_SECURITY_KEY=$(grep '^OS_SECURITY_KEY=' deployment/openshift/ibmi-agent-infra/agent-os-api/.env | cut -d= -f2-)

curl -sS -X POST "https://${API_ROUTE}/agents/ibmi-performance-monitor/runs" \
  -H "Authorization: Bearer ${OS_SECURITY_KEY}" \
  -F "message=What is the current system status?" -F "stream=false"
```

A request without the header gets `401`. That is the auth layer working.

### 6. Connect clients

Everything that talks to the platform sends the same header, `Authorization: Bearer <token>`:

| Client | How |
|---|---|
| AgentOS UI ([os.agno.com](https://os.agno.com)) | **Connect OS** → endpoint `https://<API route>`, security key = the token |
| `ixora` CLI | `ixora instances add --id prod --agentos-url https://<API route>`, paste the token as the key |
| Coding agents / MCP clients (Bob, Claude Code, Cursor) | MCP server URL `https://<API route>/mcp`, header `Authorization: Bearer <token>` |

Use your admin key only for yourself. Teammates get their own tokens — next section.

## Giving teammates access

`OS_SECURITY_KEY` is the root credential. Don't share it. Instead, mint one **service-account
token** per teammate with it. Tokens are stored hashed in the platform database, carry their
own scopes, expire, and can be revoked individually — and every run a teammate makes is
attributed to their token in sessions and traces, even though the IBM i side sees the one
shared profile.

Mint a token (the plaintext `token` in the response is shown exactly once — hand it over
out of band and never paste it into a shared channel):

```bash
API_ROUTE=$(oc get route agent-os-api -o jsonpath='{.spec.host}')
OS_SECURITY_KEY=$(grep '^OS_SECURITY_KEY=' deployment/openshift/ibmi-agent-infra/agent-os-api/.env | cut -d= -f2-)

curl -sS -X POST "https://${API_ROUTE}/service-accounts" \
  -H "Authorization: Bearer ${OS_SECURITY_KEY}" -H 'Content-Type: application/json' \
  -d '{"name": "alice", "expires_in_days": 90}'
```

With no `scopes` in the body the token gets agno's default member set: run agents, teams,
and workflows, and read sessions. To narrow it, pass scopes explicitly, e.g. run one agent
only:

```json
{"name": "alice", "expires_in_days": 90,
 "scopes": [{"scope": "agents:ibmi-performance-monitor:run", "effect": "allow"}]}
```

A caller can never mint a scope it doesn't hold, and write, delete, admin, or
service-account scopes additionally require `"allow_privileged_scopes": true` — so a
teammate's token cannot be used to mint a stronger one.

List and revoke:

```bash
curl -sS "https://${API_ROUTE}/service-accounts" -H "Authorization: Bearer ${OS_SECURITY_KEY}"
curl -sS -X DELETE "https://${API_ROUTE}/service-accounts/<id>" -H "Authorization: Bearer ${OS_SECURITY_KEY}"
```

Teammates use their token exactly like the admin key in [Connect clients](#6-connect-clients).
Rotation is revoke + re-mint.

What this gives you: who can reach the platform, per-person attribution, per-person
revocation. What it does not give you: per-user IBM i identity (everyone runs as the one
service profile) or per-user isolation of sessions and memories (any token can read any
session). Both are platform features beyond this template.

## Redeploy after changes

| Change | Do |
|---|---|
| Agent / app code | `git push` (BuildConfigs pull GitHub `main`), then `oc start-build agent-os-api`; the ImageStreamTag trigger rolls the pods |
| Tool YAMLs | validate (`validate_tools.py tools/`); add any new file to the `tools-config` generator; re-apply — the regenerated ConfigMap rolls the MCP server |
| Any `.env` | edit it, re-apply — the regenerated Secret rolls that Deployment |
| MCP server version | edit `newTag` under `images:` in `ibmi-mcp-server/kustomization.yaml` (check the release notes for env changes), re-apply |

Re-apply is always `cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . \| oc apply -f -`.
| Uncommitted code, quick test | `oc start-build agent-os-api --from-dir=.` from the repo root (production should build from pushed `main`) |

Logs: `oc logs -f deployment/agent-os-api`, `oc logs -f deployment/ibmi-mcp-server`.
Teardown: `cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . | oc delete -f -` (the PVC survives
unless you delete it too).

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `401` from the API route | Missing or wrong `Authorization: Bearer` header. Confirm `OS_SECURITY_KEY` in the API `.env` is the value you're sending; re-apply after editing |
| API pod `CrashLoopBackOff` | Bad `.env` values (model key, `DB_PASS` ≠ `POSTGRES_PASSWORD`). `oc logs deployment/agent-os-api` |
| API `ImagePullBackOff` | The `agent-os-api` build failed or hasn't finished. `oc logs -f bc/agent-os-api` |
| MCP pod logs `Refusing to start: unauthenticated HTTP transport` | The `MCP_ALLOW_UNAUTHENTICATED_HTTP` / `MCP_ALLOWED_HOSTS` lines are missing from `ibmi-mcp-server/.env` — copy them back from `.env.example` |
| MCP `403 Forbidden: Host not allowed` in API logs | `MCP_ALLOWED_HOSTS` doesn't include the name the API uses (`ibmi-mcp-server`) |
| MCP probes failing | Probes must send `Host: localhost` (they do in the shipped manifest); check `oc describe pod -l app=ibmi-mcp-server` |
| Agent runs but tools fail | IBM i credentials, or Mapepire not reachable on 8076: `oc exec deployment/ibmi-mcp-server -- env \| grep DB2i_HOST`, then `oc logs deployment/ibmi-mcp-server` |
| MCP `ImagePullBackOff` | No egress to `ghcr.io`, or the pinned tag doesn't exist for your node architecture |
| `kustomize build` fails with `is not in or below` | You forgot `--load-restrictor LoadRestrictionsNone` |

## Security notes

- The API route is the only thing exposed; it requires a bearer token. Keep the admin key
  to yourself and mint per-person tokens.
- The MCP server has no Route and runs single-tenant. Do not add a Route: it would expose
  SQL execution under the service profile to anyone who can reach it.
- All credentials are Secrets. `PRINT_ENV_ON_LOAD` is gone, so nothing dumps them to logs.
- Not shipped, worth adding for anything beyond a team test: NetworkPolicies limiting
  pod-to-pod traffic, resource requests/limits, an external or backed-up Postgres.
