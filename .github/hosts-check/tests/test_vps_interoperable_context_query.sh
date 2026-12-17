#!/usr/bin/env bash
# Deterministic test suite for query-interoperable-context.py:
# verifies positive recall, provenance preservation, multi-hop traversal,
# supersession filtering (zero stale V1 leaks), and strict abstention on
# irrelevant or malformed inputs.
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
        {"id": "std-0006", "label": "Strict FOSS Reverse Proxy Standard", "kind": "standard", "source_stores": ["agent-notebook"]},
        {"id": "caddy-edge", "label": "Caddy Tailnet Edge Listener", "kind": "service", "source_stores": ["c1-facts-db"]},
        {"id": "stale-entity", "label": "Superseded Status Node", "kind": "service", "status": "superseded", "source_stores": ["hermes"]},
    ],
    "edges": [
        {"source": "d-0046-v2", "predicate": "supersedes", "target": "d-0046-v1"},
        {"source": "d-0046-v2", "predicate": "enforces", "target": "std-0006"},
        {"source": "std-0006", "predicate": "governs", "target": "caddy-edge"},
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


# 1. Positive recall + supersession filtering (zero V1 leak)
rc, res = run_cli("What reverse proxy does d-0046 select on the VPS?", "--graph", str(graph_path))
check(rc == 0 and res["abstained"] is False, "relevant query returns grounded match")
ent_ids = {e["id"] for e in res["entities"]}
claim_ids = {c["id"] for c in res["claims"]}
edge_nodes = {e["source"] for e in res["edges"]} | {e["target"] for e in res["edges"]}
check("d-0046-v2" in ent_ids, "current v2 entity recalled")
check("d-0046-v1" not in ent_ids and "d-0046-v1" not in edge_nodes, "superseded v1 entity and edges excluded")
check("cl-v1" not in claim_ids and "cl-superseded-status" not in claim_ids, "superseded v1 and status=superseded claims excluded")
check("cl-v2" in claim_ids, "current v2 claim recalled with provenance")
check(res["graph_sha256"] == "deadbeef" * 8, "graph_sha256 provenance preserved")

# 2. Multi-hop traversal (d-0046-v2 -> std-0006 -> caddy-edge)
rc, hop_res = run_cli("d-0046 caddy wildcard", "--graph", str(graph_path), "--hops", "2")
check(rc == 0 and hop_res["abstained"] is False, "multi-hop query succeeds")
hop_edges = {(e["source"], e["predicate"], e["target"]) for e in hop_res["edges"]}
check(("d-0046-v2", "enforces", "std-0006") in hop_edges, "hop 1 edge traversed")
check(("std-0006", "governs", "caddy-edge") in hop_edges, "hop 2 edge traversed")
check(len(hop_res["edges"]) == len(hop_edges), "traversed edges are deduplicated")

# 3. Irrelevant queries strictly abstain
for neg in (
    "What is on the Tokyo office cafeteria lunch menu today?",
    "Reply with exactly: OK",
    "the and or with from",
):
    rc, neg_res = run_cli(neg, "--graph", str(graph_path))
    check(rc == 0 and neg_res["abstained"] is True and not neg_res["entities"] and not neg_res["claims"],
          f"abstained cleanly on irrelevant query: {neg!r}")

# 4. Missing and corrupt graph files fail cleanly with abstained JSON
rc, miss_res = run_cli("caddy", "--graph", str(tmp / "missing.json"))
check(rc == 1 and miss_res["abstained"] is True and "graph_missing" in miss_res["error"], "missing graph exits 1 with abstained JSON")

bad_path = tmp / "bad.json"
bad_path.write_text("{not valid json", encoding="utf-8")
rc, bad_res = run_cli("caddy", "--graph", str(bad_path))
check(rc == 1 and bad_res["abstained"] is True and "graph_read_failed" in bad_res["error"], "corrupt graph exits 1 cleanly")

list_path = tmp / "list.json"
list_path.write_text("[]", encoding="utf-8")
rc, list_res = run_cli("caddy", "--graph", str(list_path))
check(rc == 1 and list_res["abstained"] is True and list_res["error"] == "graph_invalid_root", "non-object root exits 1 cleanly")

print("PASS")
PY
