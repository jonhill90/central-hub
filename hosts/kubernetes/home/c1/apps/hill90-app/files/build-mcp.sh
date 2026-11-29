#!/bin/sh
set -eu
# Runs after build-ai.sh in the same pod. Same method for the MCP gateway: locked wheels into a virtualenv on /mcpout, then its code.
SRC=/work/src/services/mcp
test -f "$SRC/poetry.lock"
rm -rf /mcpout/venv /mcpout/app
python -m venv /mcpout/venv
/mcpout/venv/bin/pip install --no-cache-dir --disable-pip-version-check poetry==1.8.5
cd "$SRC"
VIRTUAL_ENV=/mcpout/venv POETRY_VIRTUALENVS_CREATE=false /mcpout/venv/bin/poetry install --only main --no-root --no-interaction --no-ansi
cp -r "$SRC/app" /mcpout/app
echo "built mcp-gateway $COMMIT"
