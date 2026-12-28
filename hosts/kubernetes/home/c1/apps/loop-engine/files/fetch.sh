#!/bin/sh
set -eu
# Fetch one commit of REPO_URL by its full sha, only the service's folder (sparse, blobs on demand), check it, then
# copy the code, its graphs and the hashed requirements into /app for the install step.
export HOME=/tmp GIT_TERMINAL_PROMPT=0
cd /work
rm -rf src /app/src /app/graphs /app/docs /app/packs /app/requirements.txt
mkdir src
cd src
git init -q
git remote add origin "$REPO_URL"
git config core.sparseCheckout true
printf '/%s/src/\n/%s/graphs/\n/%s/requirements.txt\n/docs/TRUSTED_LEDGER.json\n/packs/\n' "$SRC_PATH" "$SRC_PATH" "$SRC_PATH" > .git/info/sparse-checkout
git fetch -q --depth 1 --filter=blob:none origin "$COMMIT"
git checkout -q FETCH_HEAD
test "$(git rev-parse HEAD)" = "$COMMIT"
test -s "$SRC_PATH/requirements.txt"
cp -r "$SRC_PATH/src" /app/src
cp -r "$SRC_PATH/graphs" /app/graphs
cp "$SRC_PATH/requirements.txt" /app/requirements.txt
if [ -d "packs" ]; then
  cp -r packs /app/packs
fi
if [ -f "docs/TRUSTED_LEDGER.json" ]; then
  mkdir -p /app/docs
  cp "docs/TRUSTED_LEDGER.json" /app/docs/TRUSTED_LEDGER.json
fi
echo "fetched $COMMIT"
