#!/usr/bin/env bash
# Deterministic test suite for query-interoperable-context.py:
# verifies positive recall, exact provenance, true hop-1 vs hop-2 traversal,
# supersession filtering (supersedes, superseded_by, replaces, status=superseded
# on entities/claims/edges), malformed/non-UTF8 inputs, and strict abstention
# on near-miss or irrelevant queries.
set -euo pipefail

script="hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py"
t=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$t"' EXIT

python3 -I - "$script" "$t" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

script = Path(sys.argv[1])
tmp = Path(sys.argv[2])

graph = {
    "generated_at": "2026-12-17T21:00:00Z",
    "graph_content_sha256": "deadbeef" * 8,
    "stores_connected": ["agent-notebook", "c1-facts-db", "hermes", "openclaw"],
    "entities": [
        {"id": "d-0046-v1", "label": "Old Traefik VPS Reverse Proxy", "kind": "decision", "source_stores": ["agent-notebook"]},
        {"id": "d-0046-v2", "label": "Tailnet-only Caddy VPS Reverse Proxy", "kind": "decision", "source_stores": ["agent-notebook", "c1-facts-db"]},
        {"id": "d-0046-replaced", "label": "Legacy Nginx VPS Proxy", "kind": "decision", "source_stores": ["agent-notebook"]},
        {"id": "d-0046-supby", "label": "Deprecated Haproxy VPS Proxy", "kind": "decision", "source_stores": ["agent-notebook"]},
        {"id": "std-0006", "label": "Strict FOSS Standard", "kind": "standard", "source_stores": ["agent-notebook"]},
        {"id": "caddy-edge", "label": "Caddy Tailnet Edge Listener", "kind": "service", "source_stores": ["c1-facts-db"]},
        {"id": "stale-entity", "label": "Superseded Status Node", "kind": "service", "status": "superseded", "source_stores": ["hermes"]},
        {"id": "malformed-stores", "label": "Malformed Stores Node", "kind": "service", "source_stores": 12345},
    ],
    "edges": [
        {"source": "d-0046-v2", "predicate": "supersedes", "target": "d-0046-v1"},
        {"source": "d-0046-v2", "predicate": "replaces", "target": "d-0046-replaced"},
        {"source": "d-0046-supby", "predicate": "superseded_by", "target": "d-0046-v2"},
        {"source": "d-0046-v2", "predicate": "enforces", "target": "std-0006"},
        {"source": "std-0006", "predicate": "governs", "target": "caddy-edge"},
        {"source": "d-0046-v2", "predicate": "legacy_link", "target": "malformed-stores", "status": "superseded"},
        {"source": "d-0046-v1", "predicate": "used_legacy", "target": "stale-entity"},
    ],
    "claims": [
        {
            "id": "cl-v1",
            "subject": "d-0046-v1",
            "predicate": "selects_proxy",
            "object": "traefik-v1",
            "source_store": "agent-notebook",
            "evidence_ref": "docs/decisions/0046#v1",
        },
        {
            "id": "cl-replaced",
            "subject": "d-0046-replaced",
            "predicate": "selects_proxy",
            "object": "nginx-v0",
            "source_store": "agent-notebook",
            "evidence_ref": "docs/decisions/0046#v0",
        },
        {
            "id": "cl-supby",
            "subject": "d-0046-supby",
            "predicate": "selects_proxy",
            "object": "haproxy-v0",
            "source_store": "agent-notebook",
            "evidence_ref": "docs/decisions/0046#supby",
        },
        {
            "id": "cl-v2",
            "subject": "d-0046-v2",
            "predicate": "selects_proxy",
            "object": "caddy-tailnet-only",
            "source_store": "c1-facts-db",
            "evidence_ref": "docs/decisions/0046#v2",
        },
        {
            "id": "cl-hop2",
            "subject": "caddy-edge",
            "predicate": "terminates_tls",
            "object": "wildcard-acme-dns01",
            "source_store": "c1-facts-db",
            "evidence_ref": "hosts/vps-apps/caddy/apps.caddy",
        },
        {
            "id": "cl-superseded-status",
            "subject": "d-0046-v2",
            "predicate": "legacy_mode",
            "object": "open-public-port",
            "status": "superseded",
            "source_store": "hermes",
            "evidence_ref": "stale-note",
        },
        {
            "subject": "d-0046-v2",
            "predicate": "legacy_port",
            "object": "idless-superseded-token",
            "status": "superseded",
            "source_store": "hermes",
            "evidence_ref": "stale-idless",
        },
    ],
}

graph_path = tmp / "graph.json"
graph_path.write_text(json.dumps(graph), encoding="utf-8")


def run_cli(*args: str) -> tuple[int, dict]:
    proc = subprocess.run(
        [sys.executable, "-I", str(script), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.returncode, json.loads(proc.stdout)


def check(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(f"FAIL: {msg}")
    print(f"ok   {msg}")


# 1. Positive recall + full supersession filtering (supersedes/replaces/superseded_by/status=superseded)
rc, res = run_cli("What reverse proxy does d-0046 select on the VPS?", "--graph", str(graph_path))
check(rc == 0 and res["abstained"] is False, "relevant query returns grounded match")
ent_ids = {e["id"] for e in res["entities"]}
claim_ids = {c["id"] for c in res["claims"]}
edge_keys = {(e["source"], e["predicate"], e["target"]) for e in res["edges"]}
edge_nodes = {e["source"] for e in res["edges"]} | {e["target"] for e in res["edges"]}
check("d-0046-v2" in ent_ids, "current v2 entity recalled")
for stale in ("d-0046-v1", "d-0046-replaced", "d-0046-supby", "stale-entity"):
    check(stale not in ent_ids and stale not in edge_nodes, f"superseded entity {stale} excluded from entities and edges")
for stale_cl in ("cl-v1", "cl-replaced", "cl-supby", "cl-superseded-status"):
    check(stale_cl not in claim_ids, f"superseded claim {stale_cl} excluded")
rc_idless, idless_res = run_cli("legacy_port idless-superseded-token", "--graph", str(graph_path))
check(rc_idless == 0 and idless_res["abstained"] is True and not idless_res["claims"], "ID-less claim with status=superseded excluded")
check(("d-0046-v2", "legacy_link", "malformed-stores") not in edge_keys, "edge with status=superseded excluded")
cl_v2 = next(c for c in res["claims"] if c["id"] == "cl-v2")
check(cl_v2["source_store"] == "c1-facts-db" and cl_v2["evidence_ref"] == "docs/decisions/0046#v2", "exact claim provenance preserved")
check(res["graph_sha256"] == "deadbeef" * 8, "graph_sha256 provenance preserved")

# 2. True multi-hop proof: single-seed query ("d-0046 reverse proxy") reaches hop-2 edge ONLY at --hops 2
rc1, hop1 = run_cli("d-0046 reverse proxy", "--graph", str(graph_path), "--hops", "1")
rc2, hop2 = run_cli("d-0046 reverse proxy", "--graph", str(graph_path), "--hops", "2")
edges1 = {(e["source"], e["predicate"], e["target"]) for e in hop1["edges"]}
edges2 = {(e["source"], e["predicate"], e["target"]) for e in hop2["edges"]}
check(rc1 == 0 and ("d-0046-v2", "enforces", "std-0006") in edges1, "hop-1 edge present at --hops 1")
check(("std-0006", "governs", "caddy-edge") not in edges1, "hop-2 edge absent at --hops 1")
check(rc2 == 0 and ("std-0006", "governs", "caddy-edge") in edges2, "hop-2 edge reached at --hops 2")
check(len(hop2["edges"]) == len(edges2), "traversed edges are deduplicated")

# 3. Irrelevant and single-token near-miss queries strictly abstain
for neg in (
    "golf caddy salary",
    "What is on the Tokyo office cafeteria lunch menu today?",
    "Reply with exactly: OK",
    "the and or with from",
):
    rc, neg_res = run_cli(neg, "--graph", str(graph_path))
    check(rc == 0 and neg_res["abstained"] is True and not neg_res["entities"] and not neg_res["claims"],
          f"abstained cleanly on irrelevant/near-miss query: {neg!r}")

# 4. Missing, corrupt, invalid UTF-8, and non-object graph files fail cleanly with abstained JSON
rc, miss_res = run_cli("caddy", "--graph", str(tmp / "missing.json"))
check(rc == 1 and miss_res["abstained"] is True and "graph_missing" in miss_res["error"], "missing graph exits 1 with abstained JSON")

bad_path = tmp / "bad.json"
bad_path.write_text("{not valid json", encoding="utf-8")
rc, bad_res = run_cli("caddy", "--graph", str(bad_path))
check(rc == 1 and bad_res["abstained"] is True and "graph_read_failed" in bad_res["error"], "corrupt graph exits 1 cleanly")

utf8_path = tmp / "bad_utf8.json"
utf8_path.write_bytes(b"\xff\xfe\x00\x01")
rc, utf8_res = run_cli("caddy", "--graph", str(utf8_path))
check(rc == 1 and utf8_res["abstained"] is True and "UnicodeDecodeError" in utf8_res["error"], "invalid UTF-8 graph exits 1 cleanly")

list_path = tmp / "list.json"
list_path.write_text("[]", encoding="utf-8")
rc, list_res = run_cli("caddy", "--graph", str(list_path))
check(rc == 1 and list_res["abstained"] is True and list_res["error"] == "graph_invalid_root", "non-object root exits 1 cleanly")

print("PASS")
PY
