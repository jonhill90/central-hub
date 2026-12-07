---
id: D-0067
title: Move Starter-Hub out of central-hub into its own repository, which builds its image from a pinned central-hub commit and keeps D-0020's rules
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0011, D-0020]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0067 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the new repository is not created within a month of acceptance; Starter-Hub stops wrapping `hosts/rebuild-k8s.sh`; the rebuild script moves out of central-hub; or a second repository needs to ship an image built from central-hub's `hosts/`
---

# Move Starter-Hub out of central-hub into its own repository, which builds its image from a pinned central-hub commit and keeps D-0020's rules

## Context and Problem Statement

`hosts/starter-hub/` holds Starter-Hub, the owner's local day-0 page that checks, dry-runs and runs `hosts/rebuild-k8s.sh` (D-0020, proposed; spec [0014](../specs/0014-starter-hub-day0-bootstrap-container.md)). It is an application: a Python web server (`server.py`, standard library only), a single-page UI (`ui.html`) and a `Containerfile` with its `.dockerignore`. D-0011 keeps the code for every machine below Kubernetes in `hosts/`; Starter-Hub configures no machine. It is app code in an infrastructure repository.

On 2026-12-06 the owner decided that Starter-Hub belongs in a repository of its own, not in `central-hub/hosts/starter-hub/`. The owner also asked that the repository's exact name and its visibility be confirmed with them before it is created.

Every place central-hub holds or names Starter-Hub today (a `git grep -il starter-hub` on this branch):

| Kind | Paths |
|---|---|
| App code | `hosts/starter-hub/Containerfile`, `hosts/starter-hub/Containerfile.dockerignore`, `hosts/starter-hub/server.py`, `hosts/starter-hub/ui.html` |
| CI | `.github/hosts-check/starter-hub/pve_standin.py`, `.github/hosts-check/tests/test_starter_hub.py`, `.github/hosts-check/tests/test_starter_hub.sh`, `.github/hosts-check/tests/test_starter_hub_image.sh`, the `starter-hub` target and the `scripts` suite line in `.github/hosts-check/run.sh`, the `starter-hub` job in `.github/workflows/hosts.yml` |
| Records and specs | D-0020 (proposed), spec 0014 (proposed), spec [0016](../specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md) (its Starter-Hub part), the specs index |
| Docs | `hosts/README.md` (its row), runbook [rebuild-k8s-layer-with-one-command.md](../runbooks/rebuild-k8s-layer-with-one-command.md) ("From the Starter-Hub page"), `.github/hosts-check/README.md` |
| Names only | spec 0016's file name, cited by `hosts/vps-apps/compose.tailnet.draft.yaml`, `docs/reference/vps-proxy-caddy-vs-traefik-draft.md`, `docs/runbooks/set-up-the-vps-app-host.md` and the VPS tests in `.github/hosts-check/` |

The `Containerfile` copies `hosts/` whole into the image (`COPY hosts/ /opt/central-hub/hosts/`) and installs `hosts/ansible/requirements.txt`, so the image is built from a central-hub checkout. A repository of its own has to get that tree another way.

## Decision Drivers

- **Infrastructure here, apps elsewhere:** D-0011 and the owner's decision of 2026-11-30 that central-hub holds infrastructure and platform decisions only.
- **The rebuild script stays the one truth:** Starter-Hub only wraps `hosts/rebuild-k8s.sh` (D-0020 rule 1); moving it must not fork the script.
- **Reproducible:** an image says exactly which central-hub commit it wraps.
- **No new paid service and no new secret:** the image is built in CI with no push and run locally (D-0020).
- **Swappable** (AGENTS.md rule 6): either repository can change without breaking the other silently.

## Considered Options

1. **Its own repository; the image fetches a pinned central-hub commit at build time** (a build argument holding the full commit, checked against the fetched tree), the way hub-mcp's chart fetches a pinned central-hub-app commit at pod start.
2. **Its own repository, with central-hub as a git submodule** pinned to a commit.
3. **Its own repository, with no central-hub tree in the image:** the owner mounts a central-hub checkout read-only at run time, next to the private config.
4. **Keep it in `hosts/starter-hub/`** (D-0020 as written).

## Decision Outcome

Proposed option: **1**, with option 3 as a run-time override.

```mermaid
flowchart LR
  subgraph sh["starter-hub repository"]
    SRC["server.py, ui.html,<br/>Containerfile, tests"]
    CI["its CI: build amd64,<br/>no push, run --fit"]
  end
  subgraph ch["central-hub"]
    H["hosts/ at a pinned commit<br/>rebuild-k8s.sh, ansible"]
  end
  SRC --> IMG["Starter-Hub image"]
  H -->|"build argument: full commit,<br/>fetched and checked"| IMG
  CI --> IMG
  IMG -->|"run on the owner's machine,<br/>loopback only"| L["the lab, dev by default"]
  M["owner's checkout,<br/>mounted read-only"] -. "optional override" .-> IMG
```

*In words:* the Starter-Hub repository holds the server, the page, the `Containerfile` and their tests. Its image build fetches central-hub's `hosts/` at one full commit given as a build argument and checks it. CI there builds the image for amd64 without pushing and runs its dry-runs against the real `--fit`. The owner runs the image on their own machine on loopback, as D-0020 says; a central-hub checkout mounted read-only can stand in for the baked tree.

### Rules

1. **Starter-Hub's code lives in its own repository**, named and made public or private only after the owner confirms both. Creating it is the owner's step; nothing here creates it.
2. **D-0020's rules move with it unchanged:** it only wraps the script, never tears down, defaults to dev and dry run with prod apply off, binds loopback, keeps private files outside and redacts output.
3. **One pinned central-hub commit per image**, a full 40-character commit as a build argument, recorded in an image label and shown on the page. Bumping it is a pull request in the Starter-Hub repository.
4. **History is kept:** the first commit of the new repository comes from `git subtree split --prefix=hosts/starter-hub`, so `server.py`, `ui.html` and the `Containerfile` keep their history. The CI files under `.github/hosts-check/` move by plain copy with a pointer to this record.
5. **central-hub keeps a pointer, not code:** after the new repository's CI passes, one central-hub pull request removes `hosts/starter-hub/`, its tests, the `starter-hub` job and target, and points `hosts/README.md`, the runbook and spec 0014 at the new repository. D-0020 is updated in place before it is accepted, or by a decision change if it is accepted first (D-0006).
6. **central-hub's own CI keeps proving the script**, not the page: `rebuild-k8s.sh --fit` and the stage list stay tested here, so a change to the script that would break Starter-Hub's parser fails a test in central-hub too.

### Consequences

- Good: `hosts/` holds machine code only, as D-0011 says.
- Good: an image names the exact central-hub commit it wraps.
- Bad: two repositories to keep in step; a change to `rebuild-k8s.sh`'s stage format needs a Starter-Hub pull request to follow.
- Bad: one more repository for the owner to create and for the docs checks to cover.

### Confirmation

- The Starter-Hub repository's CI builds the image for linux/amd64 without pushing and runs the dry-run tests against the real `--fit` of the pinned commit, as `.github/hosts-check/tests/test_starter_hub_image.sh` does here today.
- After the removal pull request, `git grep -il starter-hub -- hosts .github` in central-hub finds no code, only pointers.
- The reviewing agent checks the image label against the build argument.

### Exit path

Moving it back is the reverse: `git subtree add --prefix=hosts/starter-hub` from the Starter-Hub repository and the CI files copied back. Dropping Starter-Hub leaves `hosts/rebuild-k8s.sh` as the one way to rebuild, as it is today.

### Extraction checklist (parked until the owner names the repository)

1. The owner confirms the repository's name (proposed: `starter-hub` under the same account) and whether it is public or private.
2. In a scratch clone: `git subtree split --prefix=hosts/starter-hub -b starter-hub-split`; push that branch as the new repository's first `main`.
3. Copy `.github/hosts-check/starter-hub/pve_standin.py`, `tests/test_starter_hub.py`, `tests/test_starter_hub.sh` and `tests/test_starter_hub_image.sh`, and the `starter-hub` job from `.github/workflows/hosts.yml`, adapted to the new layout.
4. Change the `Containerfile` from `COPY hosts/` to a fetch of central-hub at the build argument's commit, with a check of the fetched commit.
5. Add the new repository's README, a link to D-0020 and this record, and its own `SECURITY.md`.
6. When its CI passes: in central-hub, remove `hosts/starter-hub/` and the four CI files, drop the `starter-hub` target and the `scripts` suite line from `.github/hosts-check/run.sh` and the job from `hosts.yml`, and repoint `hosts/README.md`, the runbook, spec 0014 and the specs index; spec 0016 keeps its file name.
7. Record the move in `CORRECTIONS.md` with the new repository's name and first commit.

## Pros and Cons of the Options

### 1. Own repository, pinned fetch at build

- Good: reproducible, and the image works with no checkout on the owner's machine.
- Bad: the build needs network access to GitHub.

### 2. Submodule

- Good: the pin is visible in git.
- Bad: submodules are easy to leave unfetched, and a clone of the new repository silently has an empty tree.

### 3. Mounted checkout only

- Good: the simplest image.
- Bad: the image does not say what it wraps; a stale checkout on the owner's machine runs silently.

### 4. Stay in `hosts/`

- Good: no move.
- Bad: app code in the infrastructure repository, against the owner's decision of 2026-12-06.

## More Information

- Sources: D-0011, D-0020, specs 0014 and 0016, `hosts/starter-hub/Containerfile`, `.github/hosts-check/run.sh`, `.github/workflows/hosts.yml`; the owner's decision of 2026-12-06 on Starter-Hub's repository; hub-mcp's pinned-commit fetch in `hosts/kubernetes/home/c1/apps/hub-mcp/templates/app.yaml` as the model for rule 3.
- Spec: [0017](../specs/0017-docs-contradictions-adr-guards-and-repo-boundaries.md).
- Diagram: above.
