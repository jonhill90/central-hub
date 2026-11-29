---
title: Run hill90-app's knowledge manager on c1, beside its API
status: proposed
date: 2026-11-29
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Run hill90-app's knowledge manager on c1, beside its API

## What and why

The owner said yes on 2026-11-29 to the missing hill90-app services (knowledge, chat, models) on the lab copy of his earlier agent platform, so he can click through its Knowledge and Library pages and show what he wants taken into Central Hub. This change adds the first of them, the knowledge manager (`services/knowledge` in `jonhill90/hill90-app`, FastAPI): the API proxies the Library, tasks and knowledge pages to it.

It runs as a second container in the API's pod, reached on localhost, from the same pinned commit as the API. A stock Python image by digest installs the service's locked wheels at pod start (an init container, after the API's build) into an emptyDir; the container runs the code from there. The API's pod already makes the Ed25519 signing key and the internal token on its state volume; the knowledge manager reads them from the same volume, so no secret comes from the owner and none is written to Git. Its database is a second Postgres 16 with the pgvector extension (stock pgvector image by digest, its own 2 GiB volume), with trust authentication safe only because nothing but the API's pod can reach it.

Embeddings need a model router and a provider key, neither of which exists yet; the service logs "No embedding credentials configured, skipping" and keeps full-text search working. The model router (and LiteLLM) is a later change, and chat needs a provider key only the owner can give.

## Out of scope

- The model router, LiteLLM, MinIO, agent runtime and MCP gateway (later changes; Models, Chat and agent start need them).
- Embeddings (need the model router and a key).
- An image and a registry (the way off, as for hill90-app itself).

## Rules this keeps

- D-0027: Argo CD reads only this repository; the app's repository is read by a pod at a full sha in values.
- Restricted pod security, no ServiceAccount token, read-only root filesystems; the new database takes ingress only from the API's pod.
- Free and open source parts only, pinned by digest and older than 14 days: `python:3.12.12-slim-bookworm` (published 2026-02-25) and `pgvector/pgvector:0.8.6-pg16-bookworm` (published 2026-08-13).
- A sidecar has no readiness probe on purpose, so its failure cannot take the API out of its Service.
- Every pod start needs github.com, npm and PyPI.

## Acceptance criteria

### Automated

- [ ] `helm template` of `apps/hill90-app` renders and the hosts `manifests` check passes (`.github/hosts-check/run.sh manifests`).

### Manual (what the owner checks)

- [ ] `c1-read -n hill90-app get pods` shows `hill90-app-akmdb-0` and the API pod `2/2` Running, and the API's `build-knowledge` log ends with `built knowledge <sha>`.
- [ ] Signed in at `https://hill90.apps.c1.prod.<zone>/`, the Library and Knowledge pages open without an error banner.

## Points to

- [Run hill90-app on c1](../runbooks/run-hill90-app-on-c1.md).
- [Run hill90-app on c1, built at pod start from a pinned commit](2026-11-hill90-app-on-c1.md).

## Exit path

Run the service as its own Deployment (or from an image by digest) and set `knowledge.url` in `apps/hill90-app/values.yaml` to its address; or move the database to the shared one the platform picks. Delete the `knowledge` values, the sidecar, `build-knowledge` init container, `hill90-app-akmdb` and the knowledge volume to take it off c1.

## Decision log

- 2026-11-29: sidecar rather than its own Deployment, because the signing key and token the two share are made on the API's state volume and a second pod would need a way to hand them over (a Secret needs a ServiceAccount token or a secret from the owner). The URL stays a value so it can be split later.
