---
title: Run hill90-app's MCP gateway on c1, beside its API
status: proposed
date: 2026-11-29
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Run hill90-app's MCP gateway on c1, beside its API

## What and why

The owner said yes on 2026-11-29 to the missing hill90-app services on the lab copy. This adds the MCP gateway (`services/mcp` in `jonhill90/hill90-app`, FastAPI). At the pinned commit it is a stub of 77 lines: `/health`, and `/me`, which checks a Keycloak token and returns its claims. Nothing in the app calls it except the dashboard's service-health panel, which pings `/health`, so the page shows it as down until it runs.

It runs the way the knowledge manager and the model router do: one more container in the API's pod, from the same pinned commit, on the same pinned Python image, with the locked wheels installed at pod start by a third init container. It waits for the issuer file the identity stage puts in Secret `hill90-app-oidc`, verifies tokens against the realm's keys, and listens on port 8001. The API's Service gets a second port for it so the UI's pod can reach it; the Cilium policy already lets only the UI reach the API's pod. No secret is made and none comes from the owner.

## Out of scope

- A real gateway with MCP servers behind it. hill90-app's own 2026-04-04 evaluation found no consumer for one, and the code has none; this runs what exists.
- LiteLLM. It fails STD-0006 rule 2 (its README sells an Enterprise tier with Single Sign-On held back, and its LICENSE puts the `enterprise/` directory under a commercial licence). It stays off c1 until the owner picks: list it in `foss-exceptions.yaml` as pending (owner-only), or write a small OpenAI-compatible forwarder as lab glue.

## Rules this keeps

- D-0027, restricted pod security, no ServiceAccount token, read-only root filesystems, as for the other hill90-app pods.
- Free and open source parts only: the same pinned Python image as the knowledge manager, and the app's own wheels.
- No readiness probe on the sidecar, so its failure cannot take the API out of its Service.

## Acceptance criteria

### Automated

- [ ] `helm template` of `apps/hill90-app` renders and the hosts `manifests` check passes.

### Manual (what the owner checks)

- [ ] `c1-read -n hill90-app get pods` shows the API pod with one more container ready, and the `build-mcp` log ends with `built mcp-gateway <sha>`.
- [ ] The dashboard's service-health panel shows MCP as healthy.

## Points to

- [Run hill90-app on c1](../runbooks/run-hill90-app-on-c1.md).
- [Run hill90-app's model router on c1, beside its API](2026-11-hill90-model-router-on-c1.md).

## Exit path

Run the gateway as its own Deployment and set `MCP_URL` for the UI; delete the `mcp` values, the `build-mcp` init container, the `mcp-gateway` container and the Service port to take it off c1.

## Decision log

- 2026-11-29: sidecar, the same method as the other two services, because the code is a stub that needs no state. LiteLLM left out: blocked by STD-0006; Chat waits on a provider key the owner has parked, so a gateway adds nothing yet (coordinator's pick).
