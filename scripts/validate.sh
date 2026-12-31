#!/bin/bash

############################################################################
#
#    Agno Workspace Validator
#
#    Usage: ./scripts/validate.sh
#
############################################################################

CURR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${CURR_DIR}")"

# Colors
ORANGE='\033[38;5;208m'
RED='\033[31m'
DIM='\033[2m'
BOLD='\033[1m'
NC='\033[0m'

if [[ -z "${VIRTUAL_ENV:-}" ]]; then
  echo -e "${RED}Warning:${NC} no virtualenv active. Run: ${BOLD}source .venv/bin/activate${NC}"
  echo ""
fi

echo ""
echo -e "${ORANGE}▸${NC} ${BOLD}Validating workspace${NC}"
echo ""

failed=0

echo -e "${DIM}> ruff check ${REPO_ROOT}${NC}"
if ! ruff check "${REPO_ROOT}"; then
  failed=1
fi

echo ""
echo -e "${DIM}> mypy ${REPO_ROOT} --config-file ${REPO_ROOT}/pyproject.toml${NC}"
if ! mypy "${REPO_ROOT}" --config-file "${REPO_ROOT}/pyproject.toml"; then
  failed=1
fi

echo ""
echo -e "${DIM}> uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/${NC}"
if ! (cd "${REPO_ROOT}" && uv run python .agents/skills/create-agent/scripts/validate_tools.py tools/); then
  failed=1
fi

echo ""
echo -e "${DIM}> uv run python parse_mcp_tools.py${NC}"
if ! (cd "${REPO_ROOT}" && uv run python parse_mcp_tools.py); then
  failed=1
fi

echo ""
echo -e "${DIM}> MCP server version pins agree (.env.example / compose.yaml / openshift kustomization)${NC}"
env_pin=$(sed -n 's/^MCP_SERVER_VERSION=//p' "${REPO_ROOT}/.env.example")
compose_pin=$(sed -n 's/.*ibmi-mcp-server:\${MCP_SERVER_VERSION:-\([^}]*\)}.*/\1/p' "${REPO_ROOT}/compose.yaml")
kust_pin=$(sed -n 's/^  newTag: //p' "${REPO_ROOT}/deployment/openshift/ibmi-mcp-server/kustomization.yaml")
if [[ -z "$env_pin" || "$env_pin" != "$compose_pin" || "$env_pin" != "$kust_pin" ]]; then
  echo -e "${RED}MCP server version pins differ:${NC} .env.example=${env_pin:-?} compose.yaml=${compose_pin:-?} kustomization=${kust_pin:-?}"
  failed=1
else
  echo "  ${env_pin}"
fi

echo ""
if [[ $failed -eq 0 ]]; then
  echo -e "${BOLD}Done.${NC}"
else
  echo -e "${RED}${BOLD}Failed.${NC}"
fi
echo ""

exit $failed
