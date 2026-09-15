# IBM i MCP Server Component

OpenShift component for the IBM i MCP Server — the SQL tools the agents call. It runs the
**published image** `ghcr.io/ibm/ibmi-mcp-server` (amd64 / arm64 / ppc64le) at the tag
pinned under `images:` in `kustomization.yaml`; nothing is built in-cluster. It is **internal-only**: a Service the AgentOS API reaches as
`http://ibmi-mcp-server:3010/mcp`, and no Route.

## Files

| File | Purpose |
|------|---------|
| `kustomization.yaml` | Pins the image tag (`images:`); generates the `.env` Secret and the tools ConfigMap from the repo-root `tools/` |
| `ibmi-mcp-server-deployment.yaml` | Untagged image (the tag comes from `images:`), probes with `Host: localhost`, tools mount at `/app/tools` |
| `ibmi-mcp-server-service.yaml` | ClusterIP Service on port 3010 |
| `.env` | IBM i credentials and server settings — create from `.env.example`; becomes the Secret `ibmi-mcp-server-env` |
| *(repo-root `tools/*.yaml`)* | Read directly by the `tools-config` generator — nothing vendored here. Requires `--load-restrictor LoadRestrictionsNone` at build time |

## Setup

1. `cp .env.example .env` and set `DB2i_HOST`, `DB2i_USER`, `DB2i_PASS` — a dedicated,
   least-privilege IBM i service profile. Every agent run, for every caller, uses it.
2. Leave the `MCP_*` network-posture lines as shipped. ibmi-mcp-server v0.6 validates the
   `Host` header and refuses to start unauthenticated on a network address unless told to;
   `MCP_ALLOWED_HOSTS=ibmi-mcp-server` and `MCP_ALLOW_UNAUTHENTICATED_HTTP=true` are that
   opt-in for the in-cluster, no-Route case.
3. Tools come straight from the repo-root `tools/`. Validate after editing them
   (`uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/` from the
   repo root); a new YAML file must be added to the `tools-config` generator's `files:` list.

Deploy with the rest of the stack from the parent directory:
`kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -` — the flag is required because the
generator reads outside this directory.

## Upgrade

Edit `newTag` under `images:` in `kustomization.yaml` (or `kustomize edit set image
ghcr.io/ibm/ibmi-mcp-server:<tag>` from this directory) and re-apply. Check the
[release notes](https://github.com/IBM/ibmi-mcp-server/releases) for env changes; v0.6.0
introduced the Host validation and the unauthenticated-HTTP guard described above.

## Verify

```bash
oc rollout status deployment/ibmi-mcp-server --timeout=300s
oc logs -f deployment/ibmi-mcp-server
oc exec deployment/ibmi-mcp-server -- env | grep DB2i_HOST     # never print DB2i_PASS
```

## Troubleshooting

| Symptom | Cause |
|---|---|
| `Refusing to start: unauthenticated HTTP transport` | `MCP_ALLOW_UNAUTHENTICATED_HTTP=true` missing from `.env` |
| `403 Forbidden: Host not allowed` (in the API's logs) | `MCP_ALLOWED_HOSTS` lacks `ibmi-mcp-server` |
| Readiness probe failing | Probe must send `Host: localhost` (shipped); `oc describe pod -l app=ibmi-mcp-server` |
| `ImagePullBackOff` | No egress to `ghcr.io`, or no image for the node architecture |
| Tools fail against IBM i | Wrong credentials, or Mapepire (port 8076) unreachable from the cluster |

## Security

- Credentials live in a Secret, not a ConfigMap.
- Single-tenant: one IBM i profile for every caller. Per-caller access control happens at
  the AgentOS API (`OS_SECURITY_KEY` + service-account tokens), not here.
- Do not add a Route. Anyone reaching this port could run SQL as the service profile.
