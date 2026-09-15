---
name: deploy-platform
description: Take this IBM i AgentOS from the locally-proven Podman stack to production on OpenShift — preflight the oc CLI, cluster context, and the three env files (IBM i service profile, model key + OS_SECURITY_KEY, Postgres password), prepare the Kustomize inputs (namespace, tools list, MCP version), apply the manifests with the load-restrictor flag and watch the two in-cluster builds, verify the live route with an authenticated agent answer, mint teammate service-account tokens, then hand over the rebuild/logs/teardown loop. Use this skill when the user asks to deploy, ship to production, go live, or take the platform to OpenShift.
---

# Deploy the Platform

> _**Coding-agent workflow** — a `/slash-command` your coding agent (Claude Code, Codex, others) runs while developing this repo. Invoke it by name (e.g. `/deploy-platform`) or describe the task and it triggers automatically._

You are taking a locally-proven platform to OpenShift. This is a deploy onto infrastructure the user already owns — their cluster, their registry, their routes — so nothing this skill runs creates billed resources on a managed cloud; the cluster's costs are theirs and already sunk. The deploy truth lives in [`deployment/README.md`](../../../deployment/README.md) and [`deployment/openshift/README.md`](../../../deployment/openshift/README.md): Kustomize manifests for three components — `agent-os-api` and `pgvector` built in-cluster from this repo's GitHub `main`, and `ibmi-mcp-server` as a pinned published image with no Route. Conduct those docs; never invent a step they don't have.

**Be self-driving:** run every command and check yourself. Stop when progress needs a human: an `oc login` (browser/SSO), credentials only they can supply, a cluster-admin step like enabling the internal image registry. When you stop, give exact instructions — and for interactive logins, tell the user to run them in a separate terminal window, not this chat. Never read, echo, or print secret values from any `.env` — talk *about* keys, never show them; when one must be set, have the user edit the file in their editor.

**Narrate the trip:** open with the map, shaped like this, then a line as each step starts and a word when it lands:

```text
Kicking off /deploy-platform. Here's the map for this trip:

1. Read the deploy layer — deployment/ READMEs + kustomization.yaml
2. Preflight — oc + kustomize, login, the RIGHT cluster and namespace
3. Prepare inputs — three env files (incl. OS_SECURITY_KEY), tools list, MCP version, push
4. Deploy — kustomize build (with the load-restrictor flag) | oc apply, then watch the two builds
5. Prove it live — pods ready, route answering with the bearer, one real agent answer
6. Hand over — teammate tokens, rebuilds, logs, teardown

This deploys onto your own cluster — nothing here bills a new cloud account.
The exit is always one command away: kustomize build --load-restrictor LoadRestrictionsNone . | oc delete -f -.
```

On a **redeploy** — Step 4 finds the pods already running — the map is three beats (push the change, rebuild, prove it live).

## 1. Read the deploy layer

Read [`AGENTS.md`](../../../AGENTS.md), [`deployment/README.md`](../../../deployment/README.md), [`deployment/openshift/README.md`](../../../deployment/openshift/README.md), and the root [`deployment/openshift/kustomization.yaml`](../../../deployment/openshift/kustomization.yaml). Three facts shape everything after: the API and pgvector images **build from this repo's GitHub `main` via BuildConfigs** — unpushed work does not deploy; the MCP server is the **pinned published image** `ghcr.io/ibm/ibmi-mcp-server` at the tag under `images:` in `deployment/openshift/ibmi-mcp-server/kustomization.yaml` (no build, no Route, needs egress to `ghcr.io`); and the tool YAMLs the MCP server loads in-cluster are the **repo-root `tools/*.yaml` read directly** by the `tools-config` generator — which is why every `kustomize build` needs `--load-restrictor LoadRestrictionsNone`, and why a new tool file must be added to that generator's `files:` list.

## 2. Preflight

Five checks before anything is created, the third one twice:

- **CLIs.** `oc version` and `kustomize version` both answer. Missing → stop and hand over the install commands.
- **Login.** `oc whoami` (read-only probe). Not logged in → stop, hand them the `oc login` for their cluster to run in a separate terminal; re-probe when they say ready.
- **The aim.** On owned infra the deploy lands wherever the context points — check it before anything mutates: `oc whoami --show-server` and `oc project`. Say both back to the user and get an explicit "yes, that cluster, that namespace" before continuing.
- **Cluster prerequisites.** The internal image registry must be enabled (a cluster-admin step — the deployment README links the doc). If `oc get imagestreams` errors on registry grounds, stop and route it to their admin.
- **Local proof.** The stack has answered a real agent question against their IBM i locally (`podman compose up -d`, the setup-platform finish line). Local dev stays on Podman; OpenShift is the production target. Deploying an unproven stack just moves the debugging somewhere worse.

## 3. Prepare the Kustomize inputs

Work through the deployment README's checklist, confirming rather than assuming:

- **Env files.** Three of them, all generated as Secrets: `deployment/openshift/ibmi-mcp-server/.env` (the IBM i service profile — least privilege, it is the one identity every caller runs as), `deployment/openshift/ibmi-agent-infra/agent-os-api/.env` (model key, `OS_SECURITY_KEY`, `DB_PASS`), and `deployment/openshift/ibmi-agent-infra/pgvector/.env` (`POSTGRES_PASSWORD`, same value as `DB_PASS`). Check presence, not contents. If missing, copy the `.env.example` siblings and have the user fill them in their editor. Two placeholder checks are allowed because they print nothing secret: `grep -q '^OS_SECURITY_KEY=replace_with' <api .env>` and `grep -lq 'change_me' <api .env> <pgvector .env>` — a hit means the user still has to set that value (`openssl rand -hex 32` for the key).
- **Namespace.** Every `kustomization.yaml` still carrying `<NAMESPACE_PLACEHOLDER>` (root, `agent-os-api`, `pgvector`) needs the README's `find … sed` substitution with their project name, and `oc project <namespace>` must point there.
- **Tools listed.** Every `tools/*.yaml` at the repo root must appear in the `tools-config` generator's `files:` list in `deployment/openshift/ibmi-mcp-server/kustomization.yaml` — compare `ls tools/*.yaml` against it and add what's missing (validate first — `uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/`).
- **MCP version.** The `images:` pin in `deployment/openshift/ibmi-mcp-server/kustomization.yaml` is the tag that will be pulled; leave it unless the user asked to upgrade.
- **Pushed.** `git status` clean and the branch merged/pushed to GitHub `main` — the BuildConfigs pull source from there. Unpushed changes silently deploy *old* code; say so explicitly if the tree is dirty.

## 4. Deploy

```bash
cd deployment/openshift
kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -
```

The flag is not optional — the tools ConfigMap reads outside the kustomization directory. A build that fails with `is not in or below` means it was dropped.

Then watch the two builds — they can take a while on a busy cluster; keep polling, don't declare failure early. The MCP server has no build; it pulls its image:

```bash
oc logs -f bc/agent-os-api
oc logs -f bc/pgvector
```

The API and pgvector Deployments carry ImageStreamTag triggers, so each finished build rolls its pods automatically. A build that needs a manual kick: `oc start-build <name>` (add `--from-dir=.` from the repo root to build uncommitted local source — useful for a quick test, but production should build from pushed `main`).

## 5. Prove it live

Verify the platform, not just the apply. Readiness comes from the cluster — `oc rollout status` waits on each deployment's readiness probe (no host-side `curl` against health endpoints; see `AGENTS.md` → *Verifying the stack*) — and the agent run goes to the **route**, not a port-forward:

```bash
oc rollout status deployment/pgvector --timeout=300s
oc rollout status deployment/ibmi-mcp-server --timeout=300s   # readiness probe on /healthz (Host: localhost)
oc rollout status deployment/agent-os-api --timeout=300s      # readiness probe on /health
oc get pods                        # everything Running/Ready, no CrashLoopBackOff
API_ROUTE=$(oc get route agent-os-api -o jsonpath='{.spec.host}')
```

Then one agent end to end — a real question, answered from their IBM i, over the route, with the admin bearer. Load the key into a shell variable straight from the API `.env` in the same command; never echo it:

```bash
OS_SECURITY_KEY=$(grep '^OS_SECURITY_KEY=' deployment/openshift/ibmi-agent-infra/agent-os-api/.env | cut -d= -f2-)
curl -sS -X POST "https://${API_ROUTE}/agents/ibmi-performance-monitor/runs" \
  -H "Authorization: Bearer ${OS_SECURITY_KEY}" \
  -F "message=What is the current system status?" -F "stream=false"
```

Prove the gate too: the same call without the header must return `401`.

A crash-looping pod → `oc logs deployment/<name>` and `oc describe pod -l app=<name>`; the deployment README's troubleshooting table maps the common cases (ImagePullBackOff → build failed; CrashLoopBackOff → bad `.env` values; connection refused → IBM i credentials or Mapepire down). Fix and re-prove — iterate at most 2-3 times before stopping and summarizing for the user.

State the access model plainly: the API route (REST and `/mcp`) is gated by `OS_SECURITY_KEY`, the admin key, and the MCP server has no Route. On the IBM i side every caller runs as the one service profile. Teammates must **not** get the admin key — they get service-account tokens, minted with it (the README's *Giving teammates access* section: `POST /service-accounts` with a name and `expires_in_days`; the token comes back once; list with `GET`, revoke with `DELETE`). Offer to mint the first one now if the user names a teammate, and hand the token over out of band — never paste it into the chat transcript or a shared channel. Then connect the AgentOS UI at os.agno.com to the API route with the key as the security key.

## 6. Hand over the loop

Finish with what they own now:

- teammate access → mint, list, revoke service-account tokens with the admin key (README → *Giving teammates access*); rotation is revoke + re-mint
- code changes → push to `main`, then `oc start-build agent-os-api` (or `pgvector`); the ImageStreamTag trigger redeploys on build completion
- tool YAML changes → validate, add any new file to the `tools-config` generator, commit, push, re-apply — the regenerated ConfigMap rolls the MCP server
- env changes → edit the component `.env`, re-apply (`kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -`) — the regenerated Secret rolls that Deployment
- MCP server upgrade → edit `newTag` under `images:` in `deployment/openshift/ibmi-mcp-server/kustomization.yaml` (or `kustomize edit set image ghcr.io/ibm/ibmi-mcp-server:<tag>` there), check the release notes for env changes, re-apply
- logs → `oc logs -f deployment/agent-os-api` (bounded reads with `--tail` when you just need a look)
- teardown → `cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . | oc delete -f -` (confirm the namespace out loud first)
- the development loop stays local on Podman: [`/extend-agent`](../extend-agent/SKILL.md), [`/improve-agent`](../improve-agent/SKILL.md), [`/create-evals`](../create-evals/SKILL.md) — build and prove against `podman compose`, then push and rebuild.
