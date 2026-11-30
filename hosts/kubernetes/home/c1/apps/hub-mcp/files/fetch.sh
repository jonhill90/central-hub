#!/bin/sh
set -eu
# Fetch one commit of this repository by its full sha, only the server's folder (sparse, blobs on demand), check it, then
# copy the code and the hashed requirements into /app for the install step.
export HOME=/tmp GIT_TERMINAL_PROMPT=0
cd /work
rm -rf src /app/src /app/requirements.txt
mkdir src
cd src
git init -q
git remote add origin "$REPO_URL"
git config core.sparseCheckout true
printf '/%s/src/\n/%s/requirements.txt\n' "$SRC_PATH" "$SRC_PATH" > .git/info/sparse-checkout
git fetch -q --depth 1 --filter=blob:none origin "$COMMIT"
git checkout -q FETCH_HEAD
test "$(git rev-parse HEAD)" = "$COMMIT"
cp -r "$SRC_PATH/src" /app/src
cp "$SRC_PATH/requirements.txt" /app/requirements.txt
echo "fetched $COMMIT"
