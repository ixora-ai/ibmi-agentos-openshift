# IBM i AgentOS (OpenShift) — Conventions

This file is the source of truth for any coding agent (Claude Code, Codex, others)
working in this repo. `CLAUDE.md` is a symlink to this file — edit one, both update.

## What this repo is

A starter for building IBM i agents on **Agno AgentOS** — run locally with Podman,
deployed to **OpenShift** (IBM Power friendly, with watsonx model support):

- **Agents** are Python modules under `agents/`, registered explicitly in `app/main.py` —
  no registry, no autoloader, just a literal `agents=[...]` list. Six agents ship:
  `text2sql`, `performance`, `security_audit`, `library_list_security`, `ptf`, `sample`.
- **Tools** come from the **`ibmi-mcp-server`** container; agents reach it over MCP.
  - Most agents filter a YAML-defined **toolset**: tool definitions live in `tools/*.yaml`
    and compile to `tools/toolsets.json` via `parse_mcp_tools.py`.
  - The **text2sql** agent instead uses the server's **built-in tools** (the
    `--builtin-tools` / `--execute-sql` flags, set in `compose.yaml` as
    `IBMI_ENABLE_DEFAULT_TOOLS` / `IBMI_ENABLE_EXECUTE_SQL`): `list_schemas`,
    `list_tables_in_schema`, `get_table_columns`, `get_related_objects`,
    `describe_sql_object`, `validate_query`, `execute_sql`.
- **Web research**: every agent gets a `query_web(question)` tool via Agno's
  `WebContextProvider` + `ParallelMCPBackend` (`agents/utils/web_context.py`). The
  FastAPI lifespan in `app/main.py` connects/disconnects the backend. Keyless by
  default; `PARALLEL_API_KEY` raises the rate ceiling.
- **Storage** is Postgres + pgvector via `agno.db.postgres.PostgresDb` — sessions,
  memory, traces in one place.
- **MCP interface**: `mcp_server=True` in `app/main.py` mounts an MCP server
  (streamable HTTP) at `/mcp` on the same port as the REST API — chat apps and coding
  agents drive the agents through generic tools (`get_agentos_config`, `run_agent`,
  `get_sessions`, …). Don't confuse the two MCP surfaces: `/mcp` on :8000 is how
  clients drive *this platform*; `ibmi-mcp-server` on :3010 is where the agents get
  their *IBM i tools*. Locally there is no auth layer, so `/mcp` shares the API's
  network-posture boundary; the OpenShift deploy sets `OS_SECURITY_KEY`, which gates
  REST and `/mcp` behind a bearer token.
- **The runtime stack** is `podman compose up -d` → `agentos-db`, `ibmi-mcp-server`,
  `agentos-api` for local dev (hot-reloads code under `agents/`, `app/`, `db/`);
  production runs the same three components on OpenShift from the Kustomize
  manifests under `deployment/` (API and pgvector built in-cluster, MCP server pulled).

## Repo layout

```
agents/                IBM i agent modules + shared utilities
  text2sql_agent.py    NL -> SQL using the MCP server's built-in tools
  performance_agent.py / security_audit_agent.py / library_list_security_agent.py
  ptf_agent.py / sample_data_agent.py
  utils/
    common.py          AGENT_MODEL + shared instruction blocks (GUARDRAILS, DATA_HANDLING,
                       ERROR_HANDLING, AUDIT, USER_CONTEXT, WEB)
    model_selector.py  get_model() — watsonx (MyWatsonx) + delegate to Agno for the rest
    watsonx.py         MyWatsonx (streamed tool-call parsing override)
    tools.py           toolsets.json loader (get_toolset / get_toolsets / list_toolsets)
    web_context.py     Parallel web-research provider (query_web)
app/
  main.py              AgentOS instantiation, literal agent list, web lifespan
  config.yaml          chat quick-prompts per agent id
db/                    Postgres helpers (url.py, session.py)
evals/                 Eval suite (cases.py; run with `python -m evals`)
tools/                 IBM i tool YAMLs + generated toolsets.json (schema is validated
                       live from the ibmi-mcp-server repo — never stored here)
docs/                  Agent-authoring lifecycle prompts + reference docs
.agents/skills/        Coding-agent workflows (/setup-platform, /create-agent, /extend-agent,
                       /improve-agent, /create-evals, /eval-and-improve, /review-and-improve,
                       /deploy-platform); .claude/skills and .bob/skills symlink here.
                       create-agent/ also carries the tool-authoring field manuals
                       (references/) and the live-schema validator (scripts/validate_tools.py)
.bob/                  Bob config home: mcp.json (the real file — root .mcp.json symlinks
                       to it) + skills symlink
.ibmi/                 Project-scoped ibmi CLI connections (git-ignored; seeded by
                       /setup-platform — nearest .ibmi/config.yaml wins over ~/.ibmi)
scripts/               format / validate / generate_requirements / venv_setup / build_image
parse_mcp_tools.py     tools/*.yaml -> tools/toolsets.json
compose.yaml           Local stack (db + mcp + api) — podman compose
deployment/            OpenShift Kustomize manifests (API + pgvector built in-cluster, MCP pulled)
pgvector/              Postgres + pgvector image (built by the OpenShift BuildConfig)
```

## Working conventions

### Adding an agent

Mirror an existing agent module (e.g. `agents/performance_agent.py`): module-level
`AGENT_ID`/`NAME`/`DESCRIPTION`, an inline f-string `INSTRUCTIONS` composing the shared
blocks from `common.py` (`{GUARDRAILS} {DATA_HANDLING} {ERROR_HANDLING} {AUDIT} {WEB}
{USER_CONTEXT}`), a `tools=[MCPTools(...include_tools=get_toolset("..."))] + *web_tools()`
list, and a single `Agent(...)`. Register the instance in `app/main.py`'s `agents=[...]`,
add quick prompts to `app/config.yaml`, restart `agentos-api`. The
[`create-agent`](.agents/skills/create-agent/SKILL.md) skill runs this loop end to end;
[`docs/create-new-agent.md`](docs/create-new-agent.md) is the long-form field manual.

### Adding tools

Edit a `tools/*.yaml`, then **always** validate and regenerate:

```bash
uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/<file>.yaml
uv run python parse_mcp_tools.py
```

The first command validates the YAML against the authoritative ibmi-mcp-server schema —
downloaded fresh on every run and discarded, never stored in this repo. The second
regenerates `tools/toolsets.json` (the Python side reads it for toolset-name →
tool-list resolution). The MCP server auto-reloads **edits to existing YAMLs** (`YAML_AUTO_RELOAD=true`); a **new** `tools/*.yaml` file requires `podman compose up -d --force-recreate --no-deps --wait ibmi-mcp-server` (its startup tool cache survives a plain restart), then `podman compose up -d --force-recreate --no-deps --wait agentos-api` so `MCPTools` re-fetches the tool list.
Toolsets that don't appear in `toolsets.json` can't be referenced from `get_toolset(...)`.
Schema/conventions/pitfalls:
[`.agents/skills/create-agent/references/tool-design-reference.md`](.agents/skills/create-agent/references/tool-design-reference.md).
The OpenShift deploy reads the same repo-root `tools/*.yaml` directly (the
`tools-config` generator in `deployment/openshift/ibmi-mcp-server/kustomization.yaml`
lists them — add new files there).

### Model provider

One switch: `AGENT_MODEL=<provider>:<id>` in `.env` (default `anthropic:claude-sonnet-4-5`);
`AGENT_TEAM_MEMBER_MODEL` for lighter sub-agents. Resolution goes through
`agents/utils/model_selector.py`: `watsonx:` specs use the local `MyWatsonx`
(`agents/utils/watsonx.py`); every other provider is delegated to Agno's `get_model`
(`openai:`, `anthropic:`, `google:`, `groq:`, `ollama:`, …). Set the matching API key
(watsonx reads `IBM_WATSONX_API_KEY` / `IBM_WATSONX_PROJECT_ID`, and optionally
`IBM_WATSONX_URL`).

### IBM i conventions in code

Reused across SQL agents (see `agents/utils/common.py::DATA_HANDLING`):

- `FETCH FIRST N ROWS ONLY`, not `LIMIT` — Db2 for i syntax
- `UPPER()` for case-insensitive comparisons on EBCDIC strings
- Fully qualified object names: `SCHEMA.TABLE` (e.g. `QSYS2.ACTIVE_JOB_INFO`)
- Inspect schema (`get_table_columns` / `describe_sql_object`) **before** writing any
  column-referencing SQL — Tech Refresh level changes what's available
- Call `validate_query` before `execute_sql`; confirm before any destructive op

### Evals

The suite lives in [`evals/`](evals/) and runs on agno's eval runner: each `Case` in
`evals/cases.py` probes a live agent and is judged by `AgentAsJudgeEval` (`criteria`)
and/or `ReliabilityEval` (`expected_tool_calls`). Cases run the agents **in-process on
the host** against the live stack — they need `agentos-db` and `ibmi-mcp-server` up, a
model key in `.env`, and real IBM i credentials; every case runs real (read-only) SQL
against the configured system, so run the suite deliberately, not on a schedule. The
runner defaults `MCP_URL` to `http://localhost:3010/mcp` for host-side runs.

```bash
source .venv/bin/activate
python -m evals --tag smoke     # fast core: schema discovery, status, injection, PTF
python -m evals --tag release   # all cases
python -m evals --name <case>   # one case
```

Keep new cases read-only by construction (the shipped ones are), and tag them `smoke`
(fast core) or `release` (everything). The LLM judge follows `AGENT_MODEL` (resolved
through `model_selector.py`, so a watsonx judge works too); set `EVALS_JUDGE_MODEL` to
use a different judge. Results log to Postgres via `eval_db` and are visible at
os.agno.com.

Two skills work this suite from opposite ends: to author coverage — especially for
agents you build, which start with none — run
[`/create-evals`](.agents/skills/create-evals/SKILL.md); to diagnose failures and fix
in scope, run [`/eval-and-improve`](.agents/skills/eval-and-improve/SKILL.md).

### OpenShift deployment

`deployment/openshift/` holds Kustomize manifests for the API, the MCP server, and
pgvector. The API and pgvector images build in-cluster from this repo's GitHub `main`
via BuildConfigs — push before deploying. The MCP server is the pinned published image
`ghcr.io/ibm/ibmi-mcp-server` at the tag pinned under `images:` in its kustomization (multi-arch), internal-only (no Route),
single-tenant (`MCP_AUTH_MODE=none`, opted in for the in-cluster case). All three
component `.env` files become Secrets. The API route is gated by `OS_SECURITY_KEY`;
teammates get service-account tokens minted with it. Deploy with
`cd deployment/openshift && kustomize build --load-restrictor LoadRestrictionsNone . | oc apply -f -`
(the flag is required: the tools ConfigMap reads the repo-root `tools/`). The
[`deploy-platform`](.agents/skills/deploy-platform/SKILL.md) skill drives the whole
trip (preflight → inputs → apply → verify → hand-over); `deployment/README.md` is the
long-form guide. Local dev stays on Podman.

### `.env` is the user's file

It holds the IBM i credentials and the model API keys. The user creates it from
`.env.example` and edits it; skills and coding agents leave its contents to them. Nothing
needs to export or inspect it: the containers read it via `env_file`, and the `ibmi` CLI
loads `./.env` on its own (run it from the repo root).

### Verifying the stack

Prefer podman-native (locally) and `oc`-native (on the cluster) commands to find out
whether the stack is up. **Never poll or health-check `localhost` from the host shell**
(`curl -sSf http://localhost:…`, `until curl …; do sleep …; done`, `nc -z localhost …`):
on managed Windows machines that pattern — powershell → curl.exe → localhost on a
non-standard port at a sleep cadence — matches an EDR beacon signature and has isolated a
developer's laptop. Every container that matters declares a healthcheck in `compose.yaml`
(and a readiness probe in its OpenShift deployment), so compose, podman, and `oc` answer
the question without a host-side HTTP client; on macOS/Windows they run inside the
podman VM.

| Need | Command |
|---|---|
| Boot / rebuild, wait for healthy | `podman compose up -d --build --wait` |
| Restart `agentos-api` after an edit | `podman compose up -d --force-recreate --no-deps --wait agentos-api` |
| Recreate `ibmi-mcp-server` (new `tools/*.yaml`) | `podman compose up -d --force-recreate --no-deps --wait ibmi-mcp-server` |
| Is the stack up? (exit 0 = yes) | `podman healthcheck run agentos-api && podman healthcheck run ibmi-mcp-server` |
| DB + MCP server only (eval runs) | `podman compose up -d --wait agentos-db ibmi-mcp-server` |
| OpenShift: wait for a rollout | `oc rollout status deployment/agent-os-api --timeout=300s` (same for `ibmi-mcp-server`) |

Status: `podman ps --filter 'name=^(agentos-api|agentos-db|ibmi-mcp-server)$' --format '{{.Names}}\t{{.Status}}'`

`--wait` returns 0 once each started service is `healthy` (`running` for `agentos-db`,
which declares no healthcheck in `compose.yaml`) and non-zero when a container exits or turns `unhealthy` — read
`podman logs <name>` then. It is idempotent; re-run it if a tool call times out.
`--no-deps` keeps a recreate scoped to the named service (podman-compose otherwise tears
down its dependencies too). Requires a provider with `up --wait`: podman-compose ≥ 1.6.0
or docker-compose v2 (`podman compose up --help | grep -- --wait`), on podman ≥ 4.6.
Driving an agent (`curl -sS -X POST http://localhost:8000/agents/<slug>/runs …`) or
listing agents/tools is a single request, not a poll — those commands stay.

### Validation gate

Before committing, all of these must be green:

```bash
bash scripts/format.sh                      # ruff format
bash scripts/validate.sh                    # ruff check + mypy + tool YAML schema validation
podman compose up -d --wait                 # the stack starts and passes its healthchecks
```

### Don't add (deliberate cuts)

- **No `app/registry.py` / `app/factory.py`** — explicit imports in `app/main.py` only
- **No CLI** — drive agents via the AgentOS API / control plane, not a host REPL
- **No custom auth code** — single-tenant; the MCP server uses one shared IBM i
  identity from `.env`. Access control is agno's own: `OS_SECURITY_KEY` gates the API
  and `/mcp` on OpenShift, and per-teammate service-account tokens are minted from it.
  No per-user IBM i identity, no per-user data isolation.
- **No knowledge / learning scaffolding** — keep the template minimal; add what you need
  (the eval suite in `evals/` is the one exception — kept small and read-only)
- **No team-member deep-copy variants** — agents are single-form

## Working with coding agents

Dev-time **coding-agent workflows** live in [`.agents/skills/`](.agents/skills/) — the
vendor-neutral home for coding-agent assets, mirroring how `CLAUDE.md` symlinks to
`AGENTS.md`. `.claude/skills` and `.bob/skills` are committed symlinks into it, so
Claude Code and Bob pick the skills up on every clone with no setup step; other
harnesses (Codex, Cursor, …) can symlink the same folder. (Windows needs developer
mode or `core.symlinks=true` for the symlinks to materialize.) MCP client config
follows the same pattern with `.bob/` as the home: [`.bob/mcp.json`](.bob/mcp.json) is
the real file — registering the `agno-docs` server and the platform's own `/mcp`
endpoint (`agentos`) — and root `.mcp.json` symlinks to it for Claude Code.
Vendor-specific config like `.claude/settings.json` stays a real file in its own dir.

- **`/setup-platform`** — fresh clone to a running platform: Podman check (guided
  install of podman + podman-compose if missing), `.env` (model key + IBM i
  credentials), project-scoped `.ibmi/` config for the `ibmi` CLI, boot the three
  containers, prove a real agent answer against the user's IBM i, connect the
  AgentOS UI.
- **`/create-agent`** — add a new IBM i agent: design/build its SQL toolset with the
  `ibmi` CLI, scaffold the module, register it, smoke-test it live.
- **`/extend-agent`** — you drive. Add a tool or toolset, add a capability, refine
  `INSTRUCTIONS`, fix a known bug — one verified change per iteration.
- **`/improve-agent`** — Claude drives. Derives probes from the agent's `INSTRUCTIONS`
  and real usage in the database, judges, edits, re-probes. No user input needed.
- **`/create-evals`** — author eval coverage for an agent: map what its instructions and
  shared blocks promise, mine real sessions for scenarios, write read-only `Case`
  entries with toolset-grounded assertions. How a user's own agents join the suite.
- **`/eval-and-improve`** — run the eval suite, diagnose every failure (agent vs case vs
  tool SQL vs environment), fix in scope until green.
- **`/review-and-improve`** — repo-wide drift sweep (docs vs code vs config).
- **`/deploy-platform`** — take the proven local platform to OpenShift: preflight
  `oc`/`kustomize` and the cluster context, prepare the Kustomize inputs, apply and
  watch the builds, then verify the live route with an authenticated agent answer.

Invoke a skill by name (`/extend-agent`) or just describe the task — Claude Code matches
it from the skill's `description`. The long-form field manuals the skills lean on live
in `docs/*.md` (`ibmi` CLI setup, agent lifecycle) and in
`.agents/skills/create-agent/references/` (tool YAML schema + authoring loop).
