---
id: SPEC-0019
kind: spec
title: Test the OpenBao UI and its OIDC sign-in route in a real OpenBao, and Starter-Hub's Connections card in a real browser, in CI
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Test the OpenBao UI and its OIDC sign-in route in a real OpenBao, and Starter-Hub's Connections card in a real browser, in CI

## What and why

The CI rehearsal review for G9 left two items in this repository that a test can close. Each gets a check that fails if it comes back. It serves the PRD's goal that what runs on c1 is checked before it runs, and AGENTS.md rule 7 (each change ships on its own path).

1. **The store's UI and its sign-in (`INFRA-BAO-ROUTE`).** `test_openbao_route.sh` checks the route's render and the Keycloak client, and spec 0018's `test_openbao_container.sh` runs the store, but nothing ran the UI or the OIDC sign-in the route leads to. `test_openbao_container.sh` (job `openbao-smoke`) now goes on, in the same OpenBao container:
   - It renders `apps/openbao-store`'s `templates/route.yaml` with `route: true` and compares the HTTPS `HTTPRoute` to the expected text: Gateway `apps`, listener `https-short`, `openbao.<zone>` and `vault.<zone>`, Service `openbao` on 8200, the port the store listens on. The job builds the pinned helm for it, cached under a key of its own.
   - `GET /` sends a browser to `/ui/`, which answers OpenBao's UI page (`<title>OpenBao</title>`) and the script it names.
   - The `oidc` method is set up as `secrets-store-owner.sh` sets c1's store up: client `openbao`, the issuer's CA, role `owner` with `preferred_username`, scope `openid` and the UI's callback `https://openbao.<zone>/ui/vault/auth/oidc/oidc/callback` as its only redirect. The test fails if that script stops saying so.
   - The issuer is a stand-in Keycloak the test starts on loopback: HTTPS with its own CA, and only realm `lab`'s discovery document and key set. No outside network or live Keycloak is needed. The store must read the discovery document when its config is written.
   - With no token, as the UI asks, `auth_url` answers the stand-in's authorization address with client `openbao`, the routed callback, the code flow, scope `openid`, and a state and nonce.
   - Refused: a callback on `vault.<zone>` (routed, but not a Keycloak redirect), plain http, another host or another path each get an empty `auth_url`. An unknown role gets HTTP 400, and so does a callback with a state the store never gave.
2. **Starter-Hub's Connections card (`INFRA-STARTER-CONNECT-UI`).** `test_starter_hub.py` calls the server's API, and `test_starter_hub_image.sh` runs the image, but no test clicked the page. The new `test_starter_hub_connect_ui.py`, first in `run.sh starter-hub` (job `starter-hub`), drives the page in headless Chromium through Playwright for Python. That is the pair the agent box already uses (`docs/standards/components.yaml`), at the version role `agent_box` pins with hashes:
   - The real `server.py` runs on loopback with a launch token, the real `hosts/rebuild-k8s.sh`, and a private config with dev and prod. dev reaches the stand-in Proxmox API `starter-hub/pve_standin.py` and a stand-in OpenBao health endpoint. prod's Proxmox address answers nothing and prod sets no store.
   - The launch URL signs the browser in. The page shows the stage list and the dry-run preview from the live API, and the card says it has not checked yet.
   - Clicking **Check connections** runs the page's own handler. While the test holds the server's answer back, the button is disabled and the card says checking. Then two badges appear: Proxmox API ok (the stand-in's version, read with the rebuild's token) and OpenBao ok (`sys/health` 200). Each stand-in saw one GET, the page did not reload, and no token's value is in it.
   - With target prod the card clears and the preview follows. A second check shows Proxmox API failed (not reachable) and OpenBao skipped.
   - The page asks nothing outside the server and logs no error. A browser without the session gets HTTP 401 for the page and the check.

## Out of scope

- Any c1 value or switch: `openbaoRoute` and every other root value stay as they are.
- A real Keycloak sign-in through the store's UI (a code exchange and a token). The `identity` job tests the realm, and the owner's `secrets-store-owner.sh check-test` tests the live sign-in.
- Starter-Hub's other cards in a browser: runs, cancel and the preview's fit answer are tested through the API.

## Acceptance criteria

### Automated

- [x] `OPENBAO_BIN=<bao 2.7.2> test_openbao_container.sh`: PASS, the UI and OIDC steps included; with the route's backend port changed to 8201 it fails on the route.
- [x] `test_starter_hub_connect_ui.py` with Playwright 1.64.1 and its Chromium headless shell: PASS, 22 checks; with the button's handler unhooked in `ui.html` it fails.
- [x] `check_components.py`: 0 errors; ShellCheck and actionlint on the changed files.
- [ ] CI's `openbao-smoke` (with Docker) and `starter-hub` jobs: PASS on the pull request's head.

### Manual (what the owner checks)

- [ ] None: nothing on c1 changes.

## Points to (read when)

- [Set up the secrets store](../runbooks/set-up-the-secrets-store.md): read before changing the store's OIDC sign-in.
- [Spec 0018](0018-g9-closing-svgs-docs-openbao-ci-and-c1-roll.md): read for the OpenBao container test this one extends.
- [Spec 0016](0016-vps-ci-rehearsals-and-starter-hub-checks.md): read for the Starter-Hub image test.

## Decision log

- 2026-12-07: this spec is `proposed`, like specs 0013 to 0018. `done` needs approval evidence (D-0016 rule 6), which no agent can give itself.
- 2026-12-07: OpenBao 2.7.2 answers a `redirect_uri` the role does not allow with HTTP 200 and an empty `auth_url`, not an error, as Vault did. The test asserts exactly that, so a store that hands out an address fails.
- 2026-12-07: the stand-in Keycloak listens on all addresses in the Docker run, because the container reaches the runner through Docker's host gateway. It serves only a discovery document and a throwaway public key, for the length of the run.
- 2026-12-07: the browser is Playwright's Chromium headless shell, not a Node DOM, because Playwright and Chromium are already registered and pinned for the agent box, so nothing new enters the register.
- 2026-12-07: the Connections card's browser test moved with Starter-Hub's code to [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub), as its `ui` job, which passed in run 47766259595 ([spec 0022](0022-remove-starter-hub-after-standalone-repo-ci-pass.md), D-0067).
