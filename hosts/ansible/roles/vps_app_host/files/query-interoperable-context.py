#!/usr/bin/env python3
"""Zero-token, supersession-aware multi-hop query tool for the Central Hub Interoperable Context graph."""
from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

DEFAULT_GRAPH = "/opt/data/knowledge/interoperable-context/interoperable-context.json"
STOPWORDS = frozenset({
    "what", "which", "where", "when", "does", "from", "with", "that", "this", "have", "about",
    "into", "your", "their", "there", "these", "those", "currently", "between", "regarding",
    "tell", "show", "list", "give", "find", "check", "under", "over", "only", "been", "being",
    "should", "would", "could", "will", "they", "them", "then", "than", "some", "more",
})
DOMAIN_SHORT = frozenset({"c1", "vps", "mcp", "ops", "rag", "sre", "dns", "tls", "api", "k8s", "pr", "db"})
TOKEN_RE = re.compile(r"[a-z0-9][a-z0-9_.-]+")
SUPERSEDING_PREDICATES = frozenset({"supersedes", "superseded_by", "replaces"})


def tokenize(query: str) -> list[str]:
    seen: list[str] = []
    for tok in TOKEN_RE.findall(query.lower()):
        if tok in STOPWORDS:
            continue
        if len(tok) < 4 and tok not in DOMAIN_SHORT:
            continue
        if tok not in seen:
            seen.append(tok)
    return seen


def _match_tokens(tokens: list[str], hay: str) -> list[str]:
    words = set(re.findall(r"[a-z0-9][a-z0-9_.-]+", hay))
    parts = set(re.findall(r"[a-z0-9]+", hay))
    return [tok for tok in tokens if tok in words or tok in parts or (len(tok) >= 5 and tok in hay)]


def _safe_stores(raw: Any) -> str:
    if isinstance(raw, (list, tuple)):
        return " ".join(str(s) for s in raw if isinstance(s, (str, int, float)))
    if isinstance(raw, str):
        return raw
    return ""


def query_graph(graph: dict[str, Any], query: str, *, hops: int = 2, limit: int = 10) -> dict[str, Any]:
    tokens = tokenize(query)
    if not tokens:
        return {
            "abstained": True,
            "reason": "no_meaningful_query_tokens",
            "query": query,
            "entities": [],
            "claims": [],
            "edges": [],
        }

    bounded_limit = max(1, min(int(limit), 50))
    bounded_hops = max(1, min(int(hops), 3))

    entities = graph.get("entities") if isinstance(graph.get("entities"), list) else []
    claims = graph.get("claims") if isinstance(graph.get("claims"), list) else []
    edges = graph.get("edges") if isinstance(graph.get("edges"), list) else []
    need = 2 if len(tokens) >= 2 else 1

    superseded_ids: set[str] = set()
    for e in edges:
        if not isinstance(e, dict):
            continue
        if str(e.get("status", "")).lower() == "superseded":
            continue
        pred = str(e.get("predicate", "")).lower()
        if pred in SUPERSEDING_PREDICATES:
            src, tgt = str(e.get("source", "")), str(e.get("target", ""))
            victim = src if pred == "superseded_by" else tgt
            if victim:
                superseded_ids.add(victim)
    for ent in entities:
        if isinstance(ent, dict) and str(ent.get("status", "")).lower() == "superseded":
            eid = str(ent.get("id", ""))
            if eid:
                superseded_ids.add(eid)
    for cl in claims:
        if isinstance(cl, dict) and str(cl.get("status", "")).lower() == "superseded":
            cid = str(cl.get("id", ""))
            if cid:
                superseded_ids.add(cid)

    scored_entities: list[tuple[float, dict[str, Any]]] = []
    for ent in entities:
        if not isinstance(ent, dict):
            continue
        eid = str(ent.get("id", ""))
        if not eid or eid in superseded_ids:
            continue
        stores = _safe_stores(ent.get("source_stores"))
        hay = f"{eid} {ent.get('label', '')} {ent.get('kind', '')} {stores}".lower()
        matched = _match_tokens(tokens, hay)
        if len(matched) >= need:
            score = sum(2.0 if tok in eid.lower() else 1.0 for tok in matched)
            if score >= 2.0:
                scored_entities.append((score, ent))
    scored_entities.sort(key=lambda x: x[0], reverse=True)
    top_entities = [e for _, e in scored_entities[:bounded_limit]]
    seed_ids = {str(e.get("id", "")) for e in top_entities if e.get("id")}

    frontier = set(seed_ids)
    visited = set(seed_ids)
    matched_edges: list[dict[str, Any]] = []
    seen_edges: set[tuple[str, str, str]] = set()
    for _ in range(bounded_hops):
        next_frontier: set[str] = set()
        for e in edges:
            if not isinstance(e, dict):
                continue
            if str(e.get("status", "")).lower() == "superseded":
                continue
            s, t = str(e.get("source", "")), str(e.get("target", ""))
            pred = str(e.get("predicate", ""))
            if not s or not t:
                continue
            if s in superseded_ids or t in superseded_ids:
                continue
            if s in frontier or t in frontier:
                edge_key = (s, pred, t)
                if edge_key not in seen_edges:
                    seen_edges.add(edge_key)
                    matched_edges.append(e)
                if s not in visited:
                    next_frontier.add(s)
                if t not in visited:
                    next_frontier.add(t)
                if len(matched_edges) >= bounded_limit * 4:
                    break
        visited.update(next_frontier)
        frontier = next_frontier
        if not frontier or len(matched_edges) >= bounded_limit * 4:
            break

    scored_claims: list[tuple[float, dict[str, Any]]] = []
    superseded_skipped = 0
    for cl in claims:
        if not isinstance(cl, dict):
            continue
        cid = str(cl.get("id", ""))
        subj = str(cl.get("subject", ""))
        obj = str(cl.get("object", ""))
        if (
            str(cl.get("status", "")).lower() == "superseded"
            or (cid and cid in superseded_ids)
            or subj in superseded_ids
            or obj in superseded_ids
        ):
            superseded_skipped += 1
            continue
        hay = (
            f"{subj} {cl.get('predicate', '')} {obj} "
            f"{cl.get('source_store', '')} {cl.get('evidence_ref', '')}"
        ).lower()
        matched = _match_tokens(tokens, hay)
        in_graph = subj in visited or obj in visited
        if len(matched) >= need or (in_graph and len(matched) >= 1):
            score = float(len(matched)) + (1.5 if in_graph else 0.0)
            scored_claims.append((score, cl))
    scored_claims.sort(key=lambda x: x[0], reverse=True)
    top_claims = [c for _, c in scored_claims[:bounded_limit]]

    if not top_entities and not top_claims:
        return {
            "abstained": True,
            "reason": "no_matches_above_relevance_floor",
            "query": query,
            "tokens": tokens,
            "graph_sha256": graph.get("graph_content_sha256"),
            "entities": [],
            "claims": [],
            "edges": [],
        }

    return {
        "abstained": False,
        "query": query,
        "tokens": tokens,
        "graph_generated_at": graph.get("generated_at"),
        "graph_sha256": graph.get("graph_content_sha256"),
        "stores_connected": graph.get("stores_connected"),
        "superseded_filtered": superseded_skipped,
        "entities": top_entities,
        "claims": top_claims,
        "edges": matched_edges[: bounded_limit * 2],
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="Query Central Hub Interoperable Context graph (zero LLM tokens)"
    )
    ap.add_argument("query", help="Natural-language or entity query")
    ap.add_argument("--graph", default=DEFAULT_GRAPH)
    ap.add_argument("--hops", type=int, default=2)
    ap.add_argument("--limit", type=int, default=8)
    args = ap.parse_args(argv)
    p = Path(args.graph)
    if not p.is_file():
        print(json.dumps({"abstained": True, "error": f"graph_missing: {p}"}))
        return 1
    try:
        graph = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        print(json.dumps({"abstained": True, "error": f"graph_read_failed: {exc.__class__.__name__}"}))
        return 1
    if not isinstance(graph, dict):
        print(json.dumps({"abstained": True, "error": "graph_invalid_root"}))
        return 1
    out = query_graph(graph, args.query, hops=args.hops, limit=args.limit)
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
