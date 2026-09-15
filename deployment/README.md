# Deployment Guide

Deploy the IBM i AgentOS to OpenShift. The full, step-by-step guide — including how to
hand teammates their own access tokens — is [`openshift/README.md`](openshift/README.md).

## Directory Structure

| Directory | Purpose | Documentation |
|-----------|---------|---------------|
| **openshift/** | OpenShift deployment using Kustomize | [openshift/README.md](openshift/README.md) |

### OpenShift Components

| Component | Location | Image | Purpose |
|-----------|----------|-------|---------|
| **agent-os-api** | `openshift/ibmi-agent-infra/agent-os-api/` | built in-cluster from this repo | The AgentOS: agents, REST API, `/mcp` interface |
| **pgvector** | `openshift/ibmi-agent-infra/pgvector/` | built in-cluster from `pgvector/` | Postgres + pgvector: sessions, memory, traces |
| **ibmi-mcp-server** | `openshift/ibmi-mcp-server/` | pulled, `ghcr.io/ibm/ibmi-mcp-server` at the tag pinned in its `kustomization.yaml` | IBM i SQL tools the agents call (internal-only) |

## Architecture

```
┌──────────────────────────────────────────────────────────────┐
│ Clients — AgentOS UI (os.agno.com), ixora CLI, MCP clients   │
│ (Bob, Claude Code)  ·  Authorization: Bearer <token>         │
└─────────────────────────────┬────────────────────────────────┘
                              │ Route (TLS edge)
┌─────────────────────────────▼────────────────────────────────┐
│ agent-os-api  :8000   REST + /mcp                            │
│   gated by OS_SECURITY_KEY; per-teammate service-account     │
│   tokens minted from it                                      │
└───────────┬─────────────────────────────────┬────────────────┘
            │ Service                         │ Service
┌───────────▼───────────────┐   ┌─────────────▼────────────────┐
│ ibmi-mcp-server  :3010    │   │ pgvector  :5432  (PVC)        │
│ no Route · single IBM i   │   └──────────────────────────────┘
│ service profile (DB2i_*)  │
└───────────┬───────────────┘
            │ Mapepire :8076
      ┌─────▼──────┐
      │ IBM i Db2  │
      └────────────┘
```

## Quick Start

```bash
# from the repo root — three env files, all generated as Secrets
cp deployment/openshift/ibmi-mcp-server/.env.example              deployment/openshift/ibmi-mcp-server/.env
cp deployment/openshift/ibmi-agent-infra/agent-os-api/.env.example deployment/openshift/ibmi-agent-infra/agent-os-api/.env
cp deployment/openshift/ibmi-agent-infra/pgvector/.env.example     deployment/openshift/ibmi-agent-infra/pgvector/.env
#   edit: IBM i service profile (mcp), model key + OS_SECURITY_KEY + DB_PASS (api), POSTGRES_PASSWORD (pgvector)

find deployment/openshift -name kustomization.yaml -exec sed -i 's/<NAMESPACE_PLACEHOLDER>/<your_namespace>/g' {} +
oc project <your_namespace>

cd deployment/openshift
kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -    # flag required: tools are read from the repo root
oc logs -f bc/agent-os-api          # and bc/pgvector — the MCP server has no build

echo "AgentOS API: https://$(oc get route agent-os-api -o jsonpath='{.spec.host}')"
```

## Quick Reference

| Task | Command |
|------|---------|
| Deploy / re-apply | `cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . \| oc apply -f -` |
| Upgrade the MCP server | edit `newTag` under `images:` in `openshift/ibmi-mcp-server/kustomization.yaml`, re-apply |
| Pod status | `oc get pods` |
| API logs | `oc logs -f deployment/agent-os-api` |
| MCP server logs | `oc logs -f deployment/ibmi-mcp-server` |
| Rebuild the API after a push | `oc start-build agent-os-api` |
| Mint a teammate token | see [openshift/README.md → Giving teammates access](openshift/README.md#giving-teammates-access) |
| Teardown | `cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . \| oc delete -f -` |

## Troubleshooting

| Issue | Solution |
|-------|----------|
| `401` from the route | Send `Authorization: Bearer <token>`; the key is `OS_SECURITY_KEY` in the API `.env` |
| ImagePullBackOff (api / pgvector) | The build hasn't completed: `oc logs -f bc/<name>` |
| ImagePullBackOff (ibmi-mcp-server) | No egress to `ghcr.io`, or no image for the node architecture |
| CrashLoopBackOff | `oc logs deployment/<name>`; usually `.env` values (`DB_PASS` ≠ `POSTGRES_PASSWORD`, model key, IBM i credentials) |
| MCP `Refusing to start` | The `MCP_ALLOW_UNAUTHENTICATED_HTTP` / `MCP_ALLOWED_HOSTS` lines are missing from its `.env` |
| Connection refused to IBM i | Credentials, or Mapepire (8076) unreachable from the cluster |

See [openshift/README.md → Troubleshooting](openshift/README.md#troubleshooting) for the full table.

## Production Considerations

- **Access:** `OS_SECURITY_KEY` gates the API and `/mcp`; mint per-person service-account
  tokens, never share the admin key. No per-user IBM i identity and no per-user data
  isolation in this template.
- **Secrets:** all credentials are Secrets; consider Sealed Secrets or the External
  Secrets Operator for GitOps.
- **Network:** the MCP server and Postgres have no Route. Add NetworkPolicies to restrict
  pod-to-pod traffic.
- **Resources:** set requests/limits; the shipped manifests have none.
- **Database:** the PVC is the only state. Back it up, or point the API at an external Postgres.

## Resources

- **IBM i MCP Server:** https://github.com/IBM/ibmi-mcp-server
- **Agno Framework:** https://docs.agno.com
- [**Main README**](../README.md)
