---
name: deploy-platform
description: Take this IBM i AgentOS from the locally-proven Podman stack to production on OpenShift — preflight the oc CLI, cluster context, and env files, prepare the Kustomize inputs (namespace, secrets scaffolding, vendored tool YAMLs), apply the manifests and watch the S2I builds, verify the live routes with a real agent answer, then hand over the rebuild/logs/teardown loop. Use this skill when the user asks to deploy, ship to production, go live, or take the platform to OpenShift.
---

# Deploy the Platform

> _**Coding-agent workflow** — a `/slash-command` your coding agent (Claude Code, Codex, others) runs while developing this repo. Invoke it by name (e.g. `/deploy-platform`) or describe the task and it triggers automatically._

You are taking a locally-proven platform to OpenShift. This is a deploy onto infrastructure the user already owns — their cluster, their registry, their routes — so nothing this skill runs creates billed resources on a managed cloud; the cluster's costs are theirs and already sunk. The deploy truth lives in [`deployment/README.md`](../../../deployment/README.md) and [`deployment/openshift/README.md`](../../../deployment/openshift/README.md): Kustomize + source-to-image (S2I) manifests for three components — `ibmi-mcp-server`, `agent-os-api`, and `pgvector`. Conduct those docs; never invent a step they don't have.

**Be self-driving:** run every command and check yourself. Stop when progress needs a human: an `oc login` (browser/SSO), credentials only they can supply, a cluster-admin step like enabling the internal image registry. When you stop, give exact instructions — and for interactive logins, tell the user to run them in a separate terminal window, not this chat. Never read, echo, or print secret values from any `.env` — talk *about* keys, never show them; when one must be set, have the user edit the file in their editor.

**Narrate the trip:** open with the map, shaped like this, then a line as each step starts and a word when it lands:

```text
Kicking off /deploy-platform. Here's the map for this trip:

1. Read the deploy layer — deployment/ READMEs + kustomization.yaml
2. Preflight — oc + kustomize, login, the RIGHT cluster and namespace
3. Prepare inputs — env files, secrets scaffolding, vendored tools, push
4. Deploy — kustomize build | oc apply, then watch the S2I builds
5. Prove it live — pods ready, routes answering, one real agent answer
6. Hand over — rebuilds, logs, teardown

This deploys onto your own cluster — nothing here bills a new cloud account.
The exit is always one command away: kustomize build . | oc delete -f -.
```

On a **redeploy** — Step 4 finds the pods already running — the map is three beats (push the change, rebuild, prove it live).

## 1. Read the deploy layer

Read [`AGENTS.md`](../../../AGENTS.md), [`deployment/README.md`](../../../deployment/README.md), [`deployment/openshift/README.md`](../../../deployment/openshift/README.md), and the root [`deployment/openshift/kustomization.yaml`](../../../deployment/openshift/kustomization.yaml). Two facts shape everything after: the API and pgvector images **build from this repo's GitHub `main` via BuildConfigs** — unpushed work does not deploy — and the tool YAMLs the MCP server loads in-cluster are the **vendored copies** under `deployment/openshift/ibmi-mcp-server/tools/`, not the repo-root `tools/`.

## 2. Preflight

Five checks before anything is created, the third one twice:

- **CLIs.** `oc version` and `kustomize version` both answer. Missing → stop and hand over the install commands.
- **Login.** `oc whoami` (read-only probe). Not logged in → stop, hand them the `oc login` for their cluster to run in a separate terminal; re-probe when they say ready.
- **The aim.** On owned infra the deploy lands wherever the context points — check it before anything mutates: `oc whoami --show-server` and `oc project`. Say both back to the user and get an explicit "yes, that cluster, that namespace" before continuing.
- **Cluster prerequisites.** The internal image registry must be enabled (a cluster-admin step — the deployment README links the doc). If `oc get imagestreams` errors on registry grounds, stop and route it to their admin.
- **Local proof.** The stack has answered a real agent question against their IBM i locally (`podman compose up -d`, the setup-platform finish line). Local dev stays on Podman; OpenShift is the production target. Deploying an unproven stack just moves the debugging somewhere worse.

## 3. Prepare the Kustomize inputs

Work through the deployment README's checklist, confirming rather than assuming:

- **Env files.** `deployment/openshift/ibmi-mcp-server/.env` and `deployment/openshift/ibmi-agent-infra/agent-os-api/.env` exist (created from their `.env.example` siblings). Check presence, not contents. If missing, copy the examples and have the user fill in IBM i credentials and the model key in their editor.
- **Secrets scaffolding.** The RSA keypair under `deployment/openshift/ibmi-mcp-server/secrets/` must exist for `kustomize build` to succeed, even though the server runs single-tenant (`MCP_AUTH_MODE=none`) by default — generate it with the README's `ssh-keygen`/`openssl` commands if absent.
- **Namespace.** Every `kustomization.yaml` still carrying `<NAMESPACE_PLACEHOLDER>` needs the README's `find … sed` substitution with their project name, and `oc project <namespace>` must point there.
- **Vendored tools current.** If repo-root `tools/*.yaml` changed since the vendored copies were made, re-copy: `cp tools/*.yaml deployment/openshift/ibmi-mcp-server/tools/` (validate first — `uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/`).
- **Pushed.** `git status` clean and the branch merged/pushed to GitHub `main` — the BuildConfigs pull source from there. Unpushed changes silently deploy *old* code; say so explicitly if the tree is dirty.

## 4. Deploy

```bash
cd deployment/openshift
kustomize build . | oc apply -f -
```

Then watch the builds — S2I builds can take a while on a busy cluster; keep polling, don't declare failure early:

```bash
oc logs -f bc/ibmi-mcp-server
oc logs -f bc/agent-os-api
oc logs -f bc/pgvector
```

Deployments carry ImageStreamTag triggers, so each finished build rolls its pods automatically. A build that needs a manual kick: `oc start-build <name>` (add `--from-dir=.` from the repo root to build uncommitted local source — useful for a quick test, but production should build from pushed `main`).

## 5. Prove it live

Verify the platform, not just the apply. Readiness comes from the cluster — `oc rollout status` waits on each deployment's readiness probe (no host-side `curl` against health endpoints; see `AGENTS.md` → *Verifying the stack*) — and the agent run goes to the **route**, not a port-forward:

```bash
oc rollout status deployment/ibmi-mcp-server --timeout=300s   # readiness probe on /healthz
oc rollout status deployment/agent-os-api --timeout=300s      # readiness probe on /health
oc get pods                        # everything Running/Ready, no CrashLoopBackOff
API_ROUTE=$(oc get route agent-os-api -o jsonpath='{.spec.host}')
```

Then one agent end to end — a real question, answered from their IBM i, over the route:

```bash
curl -sS -X POST "https://${API_ROUTE}/agents/ibmi-performance-monitor/runs" \
  -F "message=What is the current system status?" -F "stream=false"
```

A crash-looping pod → `oc logs deployment/<name>` and `oc describe pod -l app=<name>`; the deployment README's troubleshooting table maps the common cases (ImagePullBackOff → build failed; CrashLoopBackOff → bad `.env` values; connection refused → IBM i credentials or Mapepire down). Fix and re-prove — iterate at most 2-3 times before stopping and summarizing for the user.

One boundary to state plainly: OpenShift routes give TLS, but **this template ships no API auth layer** — anyone who can reach the `agent-os-api` route can run the agents against their IBM i. If the route is public, recommend restricting it (network policies, an authenticating proxy/SSO in front, or an internal-only route), and connect the AgentOS UI at os.agno.com to the API route only once they're comfortable with who can reach it.

## 6. Hand over the loop

Finish with what they own now:

- code changes → push to `main`, then `oc start-build agent-os-api` (or `ibmi-mcp-server` / `pgvector` as relevant); the ImageStreamTag trigger redeploys on build completion
- tool YAML changes → validate, re-vendor (`cp tools/*.yaml deployment/openshift/ibmi-mcp-server/tools/`), commit, push, rebuild the MCP server
- env changes → edit the component `.env`, re-apply (`kustomize build . | oc apply -f -`), restart the deployment (`oc rollout restart deployment/<name>`)
- logs → `oc logs -f deployment/agent-os-api` (bounded reads with `--tail` when you just need a look)
- teardown → `cd deployment/openshift && kustomize build . | oc delete -f -` (confirm the namespace out loud first)
- the development loop stays local on Podman: [`/extend-agent`](../extend-agent/SKILL.md), [`/improve-agent`](../improve-agent/SKILL.md), [`/create-evals`](../create-evals/SKILL.md) — build and prove against `podman compose`, then push and rebuild.
