---
title: Run hill90-app's model router on c1, beside its API
status: proposed
date: 2026-11-29
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Run hill90-app's model router on c1, beside its API

## What and why

The owner said yes on 2026-11-29 to the missing hill90-app services on the lab copy. After the knowledge manager (spec `2026-11-hill90-knowledge-on-c1`), this adds the model router (`services/ai` in `jonhill90/hill90-app`, FastAPI): the API calls it for models, policies, usage and inference, so the Models page and the router's own routes have something to talk to.

It runs the way the knowledge manager does: a third container in the API's pod on localhost, from the same pinned commit, a stock Python image by digest with the locked wheels installed at pod start by a second init container. It reads the API's database (`hill90_api`, where the policy and usage tables live) and verifies agent tokens with the public key derived from the model-router signing key the API already makes on its state volume; the internal token and the provider-key encryption key come from the same volume. No secret comes from the owner and none is written to Git.

## Out of scope

- LiteLLM, the proxy the router calls providers through. It is not deployed, so the router starts and answers its own routes, but no model answers, and `/health/ready` reports LiteLLM unreachable.
- A provider key. Chat needs one; only the owner can give it, in the app's Connections page. Nothing here asks for it.
- MinIO, the agent runtime and the MCP gateway (later changes).

## Rules this keeps

- D-0027, restricted pod security, no ServiceAccount token, read-only root filesystems, as for the other hill90-app pods.
- The router has no port of its own outside the pod; the API reaches it on localhost.
- Free and open source parts only: the same pinned Python image as the knowledge manager.
- No readiness probe on the sidecar, so its failure cannot take the API out of its Service.

## Acceptance criteria

### Automated

- [ ] `helm template` of `apps/hill90-app` renders and the hosts `manifests` check passes.

### Manual (what the owner checks)

- [ ] `c1-read -n hill90-app get pods` shows the API pod `3/3`, and the `build-ai` log ends with `built model-router <sha>`.
- [ ] Signed in at `https://hill90.apps.c1.prod.<zone>/`, the Models page opens without an error banner (it lists no models until a provider key is added).

## Points to

- [Run hill90-app on c1](../runbooks/run-hill90-app-on-c1.md).
- [Run hill90-app's knowledge manager on c1, beside its API](2026-11-hill90-knowledge-on-c1.md).

## Exit path

Run the router as its own Deployment or from an image by digest and set `modelRouter.url` in `apps/hill90-app/values.yaml`; put LiteLLM behind `modelRouter.litellmUrl` when providers are wanted. Delete the `modelRouter` values, the `build-ai` init container and the `model-router` container to take it off c1.

## Decision log

- 2026-11-29: sidecar, for the same reason as the knowledge manager (the keys are made on the API's state volume). LiteLLM left out because it is useless without a provider key and the owner's key is his own to add.
