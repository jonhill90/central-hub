# Hermes Agent with Bubblewrap (bwrap) sandbox runtime (D-0046, ASK-07).
# Built on the VPS from the exact digest-pinned upstream canary image because upstream omits bubblewrap.
FROM docker.io/nousresearch/hermes-agent@sha256:b735b4abb1ea87e88c343ea7dbcfab854cff09adee0dd1650eb3a39410eb2bae
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends bubblewrap \
    && rm -rf /var/lib/apt/lists/*
