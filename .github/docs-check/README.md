# Docs checks

The checks D-0019 decides. This folder holds check 1 (front matter), the index generator, the glossary generator for check 4 (words), the warn-only runbook check, the decision-record guards (spec 0017), and the one command that runs all checks.

| Path | What it is |
|---|---|
| `run.sh` | The one command. `run.sh front-matter`, `run.sh links`, `run.sh markdown`, `run.sh words`, `run.sh runbooks`, `run.sh figures`, `run.sh guards`, or no argument for all seven. CI runs the same command. |
| `check_docs.py` | Check 1: reads each record's front matter as YAML 1.2, checks it against its kind's schema, then checks the rules that cross files. |
| `check_vlans.py` | Part of check 1: fails when the home VLAN file in `hosts/` differs from STD-0002's Home VLANs table in a VLAN ID, use or prefix. |
| `schemas/` | One JSON Schema 2020-12 file per kind of document, plus `common.schema.json`. |
| `tests/test_check_docs.sh` | Test cases: each breaks a good record one way and expects check 1 to fail. |
| `gen_index.py` | Writes the index tables in `docs/decisions/README.md`, `docs/standards/README.md` and `docs/specs/README.md` from each file's front matter (D-0001 "Index", D-0007 rule 3). Check 1 fails if a committed table differs; run it and commit what it writes. |
| `gen_vale_terms.py` | Check 4: writes the Vale word list and term rule in `.github/vale/` from `docs/glossary.md`. CI fails if the committed files differ. |
| `runbook_paths.py` | Check 5, warn only: lists each `hosts/` file the branch changes, renames or deletes that a runbook in `docs/runbooks/` names by its full path while the branch leaves that runbook unchanged (CLAUDE.md: a change that alters how to run something updates its runbook in the same PR). It catches a named path, not changed behaviour, and always exits 0. |
| `check_adr_guards.py` | The guards, standard library only (spec 0017): fails on a citation of a retired or folded decision ID (read from `docs/decisions/CORRECTIONS.md`) in `docs/` or the root Markdown files, a hub-mcp tool count or loop-definition count that differs from `docs/reference/images/build.py` or uses its retired phrases, a decision record whose file name and title disagree, a file that cites an owner "Decision #N" but names no record and has no `No ADR:` line, and a raw non-loopback `http://<ip>:<port>` URL under `hosts/` outside test files and allowlisted healthchecks. A line that says the ID is retired or folded, a dated log line and an approval fact pass. Citations under `hosts/` and `.github/` are counted, never gated. Passing `--json-report PATH` (or `-` for stdout) also writes a deterministic JSON report flagging accepted decision records and active standards whose referenced `hosts/` paths changed more recently than the doc (report-only). |
| `adr_guards_allowlist.json` | The files whose guard findings are warnings until the owner acts, each with its reason: accepted records, done specs and active standards only. A proposed record is never listed, and an entry with no finding fails, so the list only shrinks. |
| `tests/test_check_adr_guards.py` | Test cases for the guards, one repo in a temporary folder per case. |
| `check_repo_standard.py` | Part of `guards` (STD-0008, STD-0009), standard library only: checks root entrypoints (`README.md`, `AGENTS.md`, `CLAUDE.md` parity and symlinks), bloat threshold, placeholder directories, banned `docs/` drift folders, flat kind naming, private-notebook links, relative links, pytest basenames, and `STD-0008` structure on `STD-0008` and newer. |
| `tests/test_check_repo_standard.py` | Unit tests for `check_repo_standard.py` covering every implemented check, symlink edge cases, Markdown link/fence parsing, and CLI exit codes. |
| `check_traefik_draft.py` | Part of `front-matter` (spec 0018): the Traefik `traefik.yml` and `dynamic.yml` on `docs/reference/vps-proxy-caddy-vs-traefik-draft.md` keep the Caddy layout's rules (file provider only, no dashboard, websecure on 8443, `ipAllowList` of `100.64.0.0/10` first on every router, Cloudflare DNS-01 on Let's Encrypt staging, no written token, the zone from the environment, no `ipWhiteList`) and the same routes and backends as `hosts/vps-apps/caddy/apps.caddy`. It does not start Traefik. |
| `tests/test_check_traefik_draft.py` | Test cases for it: this tree passes, and each broken copy fails with its message. |
| `tests/test_runbook_paths.sh` | Test cases for check 5: rename, delete and edit warn; a changed runbook, an unnamed file and a change outside `hosts/` stay quiet. |
| `docs/reference/images/build.py --check` (outside this folder) | The figures check, run by `run.sh figures`: fails, naming each file, when an SVG in `docs/reference/images/` differs from what `build.py` draws from its lists. Standard library only. |
| `requirements.txt` | Python packages for check 1, pinned with hashes. |
| `package.json`, `package-lock.json` | markdownlint-cli2 for check 3, pinned by the lockfile. |
| `markdownlint.jsonc` | Check 3's settings, passed with `--config` (D-0019 rule 4). `.github/.markdownlint.jsonc` extends it with one exception for the PR template. |

## Run it locally

```sh
python3 -m venv .venv && .venv/bin/pip install --require-hashes -r .github/docs-check/requirements.txt
npm ci --prefix .github/docs-check
PATH=".venv/bin:$PATH" LYCHEE=/path/to/lychee .github/docs-check/run.sh
```

lychee 0.24.2 and Vale 3.25.1 come from their releases pages; the workflow checks each file's SHA-256. Vale's settings are in `.github/vale/vale.ini`, passed with `--config` (D-0019 rule 4), and its rules sit beside it.

No settings file sits in the repository root (D-0007 rule 10, D-0019 rule 4). An editor plugin for markdownlint or Vale needs its settings path pointed at these files.

The Markdown check lints only the files your branch adds or changes, compared with `origin/main` (set `DOCS_BASE` to compare with another commit). An existing decision record is skipped, because those change only by correction (D-0019 rule 3).

The word check reports glossary findings on every document without failing. It fails only on two rules (both D-0016 rule 5): the owner-quote rule, in every Markdown file, and the owner-name rule, in files under `docs/` only (`AGENTS.md` and `CLAUDE.md` name the owner on purpose). Both gate every Markdown file your branch adds or changes, compared with `origin/main`, including edited decision records; they skip only `docs/specs/README.md`, which holds the approval template. After you change `docs/glossary.md`, run `python3 .github/docs-check/gen_vale_terms.py` and commit what it writes.

A PR that changes this folder or `.github/workflows/docs.yml` says so in its title (D-0019 rule 9).
