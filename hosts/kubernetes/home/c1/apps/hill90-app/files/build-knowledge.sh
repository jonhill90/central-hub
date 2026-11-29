#!/bin/sh
set -eu
# Runs after build-api.sh in the same pod, which left the checked-out commit in /work/src. Installs the knowledge manager's
# locked dependencies (wheels only, from the lockfile) into a virtualenv and copies its code, both onto /kout, the path the
# app container mounts too (a virtualenv keeps absolute paths).
SRC=/work/src/services/knowledge
test -f "$SRC/poetry.lock"
rm -rf /kout/venv /kout/app
python -m venv /kout/venv
/kout/venv/bin/pip install --no-cache-dir --disable-pip-version-check poetry==1.8.5
cd "$SRC"
VIRTUAL_ENV=/kout/venv POETRY_VIRTUALENVS_CREATE=false /kout/venv/bin/poetry install --only main --no-root --no-interaction --no-ansi
cp -r "$SRC/app" /kout/app
echo "built knowledge $(cd /work/src && git rev-parse HEAD)"
