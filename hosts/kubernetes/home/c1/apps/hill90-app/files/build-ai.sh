#!/bin/sh
set -eu
# Runs after build-knowledge.sh in the same pod. Same method for the model router: locked wheels into a virtualenv on /aiout, then its code.
SRC=/work/src/services/ai
test -f "$SRC/poetry.lock"
rm -rf /aiout/venv /aiout/app
python -m venv /aiout/venv
/aiout/venv/bin/pip install --no-cache-dir --disable-pip-version-check poetry==1.8.5
cd "$SRC"
VIRTUAL_ENV=/aiout/venv POETRY_VIRTUALENVS_CREATE=false /aiout/venv/bin/poetry install --only main --no-root --no-interaction --no-ansi
cp -r "$SRC/app" /aiout/app
echo "built model-router $COMMIT"
