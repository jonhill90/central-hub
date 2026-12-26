# Ephemeral containerized GitHub Actions runner (STD-0006, strict FOSS).
# Matches the repo's pinned actions/runner version in hosts/ansible/roles/ci_runner/defaults/main.yml.
# Base image pinned by linux/amd64 manifest digest (ubuntu:24.04).
FROM --platform=linux/amd64 ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a

ARG RUNNER_VERSION=2.338.2
ARG RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
ARG RUNNER_UID=1001
ARG RUNNER_GID=1001

ENV DEBIAN_FRONTEND=noninteractive \
    RUNNER_HOME=/home/runner/actions-runner \
    RUNNER_WORK_DIR=/home/runner/work \
    RUNNER_TOOL_CACHE=/home/runner/_tool

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
      jq \
      libicu74 \
      libkrb5-3 \
      libssl3 \
      libstdc++6 \
      tar \
      zlib1g \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid "${RUNNER_GID}" runner \
    && useradd --uid "${RUNNER_UID}" --gid "${RUNNER_GID}" --create-home --shell /bin/bash runner \
    && mkdir -p "${RUNNER_HOME}" "${RUNNER_WORK_DIR}" "${RUNNER_TOOL_CACHE}" /opt/runner-cache

WORKDIR "${RUNNER_HOME}"

RUN curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 \
      -o /tmp/actions-runner.tgz \
      "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" \
    && echo "${RUNNER_SHA256}  /tmp/actions-runner.tgz" | sha256sum --check \
    && tar -xzf /tmp/actions-runner.tgz -C "${RUNNER_HOME}" \
    && rm -f /tmp/actions-runner.tgz \
    && chown -R runner:runner /home/runner \
    && chmod 0755 "${RUNNER_TOOL_CACHE}"

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

USER runner:runner

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
