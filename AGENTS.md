# IBM i AgentOS (Docker + OpenShift) — Conventions

This file is the source of truth for any coding agent (Claude Code, Codex, others)
working in this repo. `CLAUDE.md` is a symlink to this file — edit one, both update.

## What this repo is

A starter for building IBM i agents on **Agno AgentOS** — runnable locally with Docker
and deployable to **OpenShift** (IBM Power, with watsonx model support):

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
- **The runtime stack** is `docker compose up -d` → `agentos-db`, `ibmi-mcp-server`,
  `agentos-api`. Local dev hot-reloads code under `agents/`, `app/`, `db/`.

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
tools/                 IBM i tool YAMLs + generated toolsets.json + schema
docs/                  Agent-authoring lifecycle prompts + reference docs
scripts/               format / validate / generate_requirements / venv_setup / build_image
parse_mcp_tools.py     tools/*.yaml -> tools/toolsets.json
compose.yaml           Local stack (db + mcp + api)
deployment/            OpenShift Kustomize + S2I manifests (API, MCP, pgvector)
pgvector/              Postgres + pgvector image (built by the OpenShift BuildConfig)
```

## Working conventions

### Adding an agent

Mirror an existing agent module (e.g. `agents/performance_agent.py`): module-level
`AGENT_ID`/`NAME`/`DESCRIPTION`, an inline f-string `INSTRUCTIONS` composing the shared
blocks from `common.py` (`{GUARDRAILS} {DATA_HANDLING} {ERROR_HANDLING} {AUDIT} {WEB}
{USER_CONTEXT}`), a `tools=[MCPTools(...include_tools=get_toolset("..."))] + *web_tools()`
list, and a single `Agent(...)`. Register the instance in `app/main.py`'s `agents=[...]`,
add quick prompts to `app/config.yaml`, restart `agentos-api`. See
[`docs/create-new-agent.md`](docs/create-new-agent.md).

### Adding tools

Edit a `tools/*.yaml` (schema in `tools/sql-tools-config.schema.json`), then **always**:

```bash
uv run python parse_mcp_tools.py
```

This regenerates `tools/toolsets.json` (the Python side reads it for toolset-name →
tool-list resolution). The MCP server picks up YAML changes via `YAML_AUTO_RELOAD=true`.
Toolsets that don't appear in `toolsets.json` can't be referenced from `get_toolset(...)`.

### Model provider

One switch: `AGENT_MODEL=<provider>:<id>` in `.env` (default `anthropic:claude-sonnet-4-5`);
`AGENT_TEAM_MEMBER_MODEL` for lighter sub-agents. Resolution goes through
`agents/utils/model_selector.py`: `watsonx:` specs use the local `MyWatsonx`
(`agents/utils/watsonx.py`); every other provider is delegated to Agno's `get_model`
(`openai:`, `anthropic:`, `google:`, `groq:`, `ollama:`, …). Set the matching API key
(watsonx reads `WATSONX_API_KEY` / `WATSONX_PROJECT_ID`).

### IBM i conventions in code

Reused across SQL agents (see `agents/utils/common.py::DATA_HANDLING`):

- `FETCH FIRST N ROWS ONLY`, not `LIMIT` — Db2 for i syntax
- `UPPER()` for case-insensitive comparisons on EBCDIC strings
- Fully qualified object names: `SCHEMA.TABLE` (e.g. `QSYS2.ACTIVE_JOB_INFO`)
- Inspect schema (`get_table_columns` / `describe_sql_object`) **before** writing any
  column-referencing SQL — Tech Refresh level changes what's available
- Call `validate_query` before `execute_sql`; confirm before any destructive op

### Validation gate

Before committing, all of these must be green:

```bash
bash scripts/format.sh                      # ruff format
bash scripts/validate.sh                    # ruff check + mypy + tool YAML schema validation
docker compose up -d && \
  curl -sSf http://localhost:8000/health    # the stack actually starts
```

### OpenShift deployment

`deployment/openshift/` holds Kustomize + source-to-image (S2I) manifests for the API,
the MCP server, and pgvector. The API and pgvector images build from this repo's GitHub
`main` via BuildConfigs — push before deploying. The MCP server's RSA `secrets/`
(`ibmi-mcp-secrets`) are scaffolding for the optional IBM i HTTP-auth mode; the server
runs single-tenant (`MCP_AUTH_MODE=none`) by default. Deploy with
`kustomize build deployment/openshift | oc apply -f -`. See `deployment/README.md`.

### Don't add (deliberate cuts)

- **No `app/registry.py` / `app/factory.py`** — explicit imports in `app/main.py` only
- **No CLI** — drive agents via the AgentOS API / control plane, not a host REPL
- **No API-side auth layer** — single-tenant; the MCP server uses one shared IBM i
  identity from `.env`. (The OpenShift deploy ships RSA-secret scaffolding for the
  optional MCP `ibmi` auth mode, but no per-request auth code.)
- **No knowledge / learning / evals scaffolding** — keep the template minimal; add what you need
- **No team-member deep-copy variants** — agents are single-form
```
