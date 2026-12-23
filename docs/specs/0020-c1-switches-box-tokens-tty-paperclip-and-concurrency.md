---
id: SPEC-0020
kind: spec
title: Turn on loop-engine's box tokens, box terminal and Paperclip adapter on c1, raise its run limit to 8, and roll c1's apps to 0b0a7b98
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Turn on loop-engine's box tokens, box terminal and Paperclip adapter on c1, raise its run limit to 8, and roll c1's apps to 0b0a7b98

## What and why

central-hub-app's specs 0058 and 0059 added three switches to loop-engine's `serve`, each off by default: box tokens (`LOOP_ENGINE_BOX_TOKENS`), the box terminal (`LOOP_ENGINE_BOX_TTY`) and the Paperclip adapter (`LOOP_ENGINE_PAPERCLIP_ENABLED`). Spec 0018 left them without a value on c1. The owner approved turning all three on for c1, and raising `maxConcurrentRuns` from 2 to 8. This change wires them into the loop-engine chart, turns them on in c1's values, and rolls c1's apps to the app's newest main commit. It serves the PRD's goal of running the hub's loops on c1, and AGENTS.md rule 7 (each change ships on its own path).

1. **The pin roll.** `apps/central-hub-app`, `apps/hub-mcp` and `apps/loop-engine` pin `0b0a7b985d1f7c70f70deef43ed925f8d1b64af1` (central-hub-app#70, app spec 0064), as spec 0018 and #1133 did for earlier commits. Between `935a4339` and `0b0a7b98` only the web app, its tests, scripts and docs change. `services/loop-engine`, `services/mcp` and `loop_schema.sql` are the same, so facts-db's `files/loop-schema.sql` is unchanged.
2. **The run limit.** `maxConcurrentRuns: 8` (the chart takes 1 to 64, the app's `dispatch.MAX_CONCURRENT`). 8 is also `serve`'s own default.
3. **Box tokens.** `liveBoxes.boxTokens`, a real boolean, refused `true` without `liveBoxes.enabled: true`. `true` gives the server container `LOOP_ENGINE_BOX_TOKENS=1`. The box namespace's Role `loop-engine-boxes` then gets one more rule: `create` and `delete` on `secrets`, with no `get`, `list` or `watch`. Those are the only two calls `box_live.py` makes on Secrets at `0b0a7b98`: `POST` of the box's immutable `<job>-token` Secret before its Job, and `DELETE` of it when the Job is refused or the box stops. RBAC can't bound `create` by name, so the rule has no `resourceNames`. The token key is derived from `api-token` (`box_auth.py`), so no new secret is stored. This loosens proposed D-0014 rule 2, which is updated in place. No ClusterSecretStore lists `hub-agents`, still.
4. **The box terminal.** `liveBoxes.tty`, `off` or `k8s`, refused `k8s` without `liveBoxes.enabled: true`. The app's `local` (a shell on loop-engine's own pod) is refused. `k8s` gives the server container `LOOP_ENGINE_BOX_TTY=k8s`. The terminal is the box pod's `exec` with stdin and a tty, which the Role already grants (`create` on `pods/exec`). The watch relay would need `pods/portforward`, which is not granted, so it answers `unreachable`.
5. **The Paperclip adapter.** `paperclip.enabled`, a real boolean. `true` gives the server container `LOOP_ENGINE_PAPERCLIP_ENABLED=1` and nothing else. Paperclip runs on the VPS, which c1 reaches only through the vps-egress proxy. loop-engine gets no `LOOP_ENGINE_VPS_EGRESS_*` variable and the root's `vpsEgressEnabled` stays `false`, so a call to the VPS answers `egress_not_allowed`.
6. **Docs.** [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md) gets the two new steps in Part 5 and new Parts 7 and 8, and [Live switches and costs on c1](../reference/live-switches-and-costs.md) gets the three rows and the new limit. Both figures now show loop-engine admitting `hub-agent-box` pods on 8090, which #1130 put in the chart.

## Out of scope

- `secretVault.backend: openbao`: the ConfigMap `loop-engine/openbao-ca` and the login role `auth/kubernetes/role/loop-engine` must exist on c1 first, or the pod waits for the CA.
- `vpsEgressEnabled` and any loop-engine proxy wiring: key `c1/vps-egress-authkey` must exist in OpenBao first.
- `pods/portforward` for the watch relay, and `LOOP_ENGINE_BOX_WATCH_IMAGE`.
- `providerSecrets`, `workerToken` and `workerRoute`, which stay off.
- Accepting D-0014 or any other record.

## Acceptance criteria

### Automated

- [x] `.github/hosts-check/tests/test_loop_engine_chart.sh`: PASS at the new pin. c1's live values equal the baseline with every live switch set by hand. Box tokens alone add only the env variable and the one Secret rule (`create`, `delete`) to the box Role. The terminal alone adds only its variable, and Paperclip alone adds only its own. Every refusal fails for its own reason: quoted booleans, `tty` `local`, `K8s`, empty or `true`, and either switch on without live boxes.
- [x] `.github/hosts-check/tests/test_loop_engine_openbao_vault.sh`: PASS, with its baseline turning the new switches off.
- [x] `.github/hosts-check/tests/test_secret_store_conditions.sh`: PASS; no store lists `hub-agents`.
- [x] `.github/docs-check/run.sh front-matter`, `links`, `runbooks` and `guards`: exit 0.

### Manual (what the owner checks)

- [ ] After the merge and Argo CD's sync, loop-engine's log says `at most 8 at once`, `box tokens on (1800 s)` and `terminal k8s; watch sidecar off`.
- [ ] A live box's lifecycle shows `box token minted`, `c1-read get secret -n hub-agents` lists its `<job>-token`, and stopping the box removes it.
- [ ] `GET /workbench/paperclip/status` says `enabled` true.

## Points to (read when)

- [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md), Parts 5, 7 and 8: read before changing any of these switches.
- [D-0014](../decisions/0014-run-live-agent-boxes-in-their-own-restricted-hub-agents-namespace.md): read before giving the box Role any other right.

## Decision log

- 2026-12-07: this spec is `proposed`, like specs 0013 to 0019. `done` needs the owner's acceptance evidence (D-0016 rule 6), which no agent can give itself.
- 2026-12-07: the Secret rule is `create` and `delete` only, from `box_live.py` at `0b0a7b98`, which never reads, lists or watches a Secret. `pods/portforward` is left out, so the watch relay stays unreachable.
- 2026-12-07: `liveBoxes.tty` takes `off` or `k8s` only. The app's `local` runs a shell on the server's own machine and is meant for development and CI.
