# Hermes Agent with the Bubblewrap (bwrap) sandbox runtime, the Claude Code CLI and Graphify (D-0046, ASK-07, Stage 9).
# Built on the VPS from the exact digest-pinned upstream canary image because upstream omits all three.
# compose.yaml's image tag ends in the first 12 hex digits of this file's sha256, so any edit here needs a new tag and
# the next apply builds it; an unchanged file keeps its tag and builds nothing. test_vps_compose.sh checks the match.
FROM docker.io/nousresearch/hermes-agent@sha256:b735b4abb1ea87e88c343ea7dbcfab854cff09adee0dd1650eb3a39410eb2bae
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends bubblewrap python3-venv python3-yaml \
    && rm -rf /var/lib/apt/lists/*
# The official Claude Code CLI, for the claude-subscription-directsdk plugin. Root owns it and it does not update itself,
# so the pin holds. Proprietary: docs/standards/foss-exceptions.yaml.
ENV DISABLE_AUTOUPDATER=1
RUN npm install -g --no-audit --no-fund --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code@2.1.353 \
    && npm cache clean --force \
    && ln -sf "$(npm prefix -g)/bin/claude" /usr/local/bin/claude \
    && claude --version
# Graphify (Apache-2.0) in its own venv on Debian's Python, so its dependencies never meet /opt/hermes/.venv.
RUN /usr/bin/python3 -m venv /opt/graphify-venv \
    && /opt/graphify-venv/bin/pip install --no-cache-dir graphifyy==0.9.131 \
    && ln -sf /opt/graphify-venv/bin/graphify /usr/local/bin/graphify \
    && test -x /usr/local/bin/graphify
