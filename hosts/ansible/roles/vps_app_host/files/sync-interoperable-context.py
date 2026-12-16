#!/usr/bin/env python3
"""Interoperable Context & Typed Graph Engineering Bridge for VPS app hosts.

Unifies the four Central Hub knowledge/memory stores under:
  interoperable-context.org/v1 + arXiv:2608.21156v2 + central-hub-ontology/v2

Stores unified (zero secrets read or written; lab-blind D-0046 rule 3 enforced):
  1. agent-notebook : authoritative 01a-atomic, 01h-handbook, 01r-research, 03-areas
  2. hermes         : grounded-recall traces, holographic/profile metadata, kanban & non-secret state
  3. openclaw       : knowledge registry/vault/sqlite + revision history, memory-wiki, Paperclip metadata
  4. c1-facts-db    : outbound read-only snapshot (lab-blind boundary)

All host labels, paths, container names, and sync targets are configurable via
CLI flags or environment variables (no hardcoded private hostnames or secrets).
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import socket
import sqlite3
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

NOTEBOOK_ALLOWED = (
    "01-notes/01a-atomic",
    "01-notes/01h-handbook",
    "01-notes/01r-research",
    "03-areas",
)
NOTEBOOK_FORBIDDEN = ("01t-tasks", "01w-worklogs", "01i-incidents", "99-meta")

CREDENTIAL_RE = re.compile(
    r"(?:^|[\s:/=\"'(])(?:sk-[A-Za-z0-9_-]{8,}|sk_(?:live|test)_|ghp_|gho_|ghs_|ghu_|github_pat_|xox[abprs]-|bearer\s+[A-Za-z0-9._~+/=-]{8,})|-----BEGIN [A-Z ]*PRIVATE KEY-----",
    re.I,
)
WIKILINK_RE = re.compile(r"\[\[([^\]|#]+)")
DECISION_STATE_RE = re.compile(
    r"^\*Decision state:\*\s*\*\*(proposed|accepted|rejected|superseded)\*\*", re.M
)
SAFE_CONTAINER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$")
SAFE_OWNER_RE = re.compile(r"^[a-z_][a-z0-9_-]{0,31}:[a-z_][a-z0-9_-]{0,31}$")
REL_PREDS = {
    "in_area",
    "in_project",
    "depends_on",
    "includes",
    "cites_repository",
    "supersedes",
    "implements",
    "runs_on",
    "reads",
    "writes",
}


@dataclass(frozen=True)
class SyncTarget:
    path: Path
    owner: str | None = None


@dataclass(frozen=True)
class SyncConfig:
    host_label: str
    out_dir: Path
    notebook_root: Path
    c1_snapshot_path: Path
    hermes_data_dir: Path
    openclaw_data_dir: Path
    paperclip_container: str = "paperclip-db"
    docker_bin: str = "docker"
    skip_paperclip_db: bool = False
    sync_targets: tuple[SyncTarget, ...] = field(default_factory=tuple)


def sanitize(text: str, max_len: int = 240) -> str:
    if not text:
        return ""
    cleaned = " ".join(str(text).split())
    if CREDENTIAL_RE.search(cleaned):
        return "[REDACTED_CREDENTIAL]"
    return cleaned[:max_len]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_frontmatter(text: str) -> dict[str, str]:
    if not text.startswith("---"):
        return {}
    end = text.find("\n---", 3)
    if end == -1:
        return {}
    fm: dict[str, str] = {}
    for line in text[3:end].splitlines():
        if ":" not in line or line.startswith((" ", "\t", "-")):
            continue
        key, value = line.split(":", 1)
        key = key.strip().lower()
        value = value.strip().strip('"').strip("'")
        if key:
            fm[key] = value
    return fm


def _atomic_write_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(content)
    os.replace(tmp, path)


def _psql_json(sql: str, container: str, docker_bin: str) -> list[dict[str, Any]]:
    if not SAFE_CONTAINER_RE.fullmatch(container):
        raise ValueError("paperclip container name contains invalid characters")
    cmd = [
        docker_bin,
        "exec",
        container,
        "psql",
        "-U",
        "paperclip",
        "-d",
        "paperclip",
        "-t",
        "-A",
        "-c",
        f"SELECT COALESCE(json_agg(t), '[]'::json) FROM ({sql}) t;",
    ]
    raw = subprocess.check_output(cmd, text=True, timeout=10).strip()
    return json.loads(raw) if raw else []


def sync_context(cfg: SyncConfig) -> dict[str, Any]:
    cfg.out_dir.mkdir(parents=True, exist_ok=True)

    entities_by_id: dict[str, dict[str, Any]] = {}
    claims_by_id: dict[str, dict[str, Any]] = {}
    edges_set: set[tuple[str, str, str, str]] = set()
    store_stats: dict[str, dict[str, int]] = {
        "agent-notebook": {"entities": 0, "claims": 0, "edges": 0, "supersessions": 0},
        "hermes": {"entities": 0, "claims": 0, "edges": 0, "supersessions": 0},
        "openclaw": {"entities": 0, "claims": 0, "edges": 0, "supersessions": 0},
        "c1-facts-db": {"entities": 0, "claims": 0, "edges": 0, "supersessions": 0},
    }

    def add_entity(eid: str, kind: str, label: str, store: str, extra: dict[str, Any] | None = None) -> None:
        eid_clean = sanitize(eid, 180)
        if not eid_clean:
            return
        if eid_clean not in entities_by_id:
            rec: dict[str, Any] = {
                "id": eid_clean,
                "kind": sanitize(kind, 48),
                "label": sanitize(label, 180) or eid_clean,
                "source_stores": [store],
            }
            if extra:
                for k, v in extra.items():
                    if v is not None:
                        rec[k] = sanitize(v, 180) if isinstance(v, str) else v
            entities_by_id[eid_clean] = rec
            store_stats[store]["entities"] += 1
        elif store not in entities_by_id[eid_clean]["source_stores"]:
            entities_by_id[eid_clean]["source_stores"].append(store)
            entities_by_id[eid_clean]["source_stores"].sort()
            store_stats[store]["entities"] += 1

    def add_claim(
        cid: str,
        subject: str,
        predicate: str,
        obj: str,
        store: str,
        trust_grade: str,
        evidence_kind: str,
        evidence_ref: str,
        evidence_sha256: str,
        recorded_at: str | None = None,
        supersedes: str | None = None,
    ) -> None:
        cid_clean = sanitize(cid, 180)
        if not cid_clean or cid_clean in claims_by_id:
            return
        obj_clean = sanitize(obj, 260)
        if obj_clean == "[REDACTED_CREDENTIAL]":
            return
        rec: dict[str, Any] = {
            "id": cid_clean,
            "subject": sanitize(subject, 180),
            "predicate": sanitize(predicate, 64),
            "object": obj_clean,
            "source_store": store,
            "trust_grade": trust_grade,
            "evidence_kind": evidence_kind,
            "evidence_ref": sanitize(evidence_ref, 220),
            "evidence_sha256": evidence_sha256,
        }
        if recorded_at:
            rec["recorded_at"] = sanitize(recorded_at, 40)
        if supersedes:
            rec["supersedes"] = sanitize(supersedes, 180)
            store_stats[store]["supersessions"] += 1
        claims_by_id[cid_clean] = rec
        store_stats[store]["claims"] += 1

    def add_edge(src: str, predicate: str, dst: str, store: str) -> None:
        key = (sanitize(src, 180), sanitize(predicate, 64), sanitize(dst, 180), store)
        if key[0] and key[1] and key[2] and key not in edges_set:
            edges_set.add(key)
            store_stats[store]["edges"] += 1
            if predicate == "supersedes":
                store_stats[store]["supersessions"] += 1

    host_entity_id = f"host:{sanitize(cfg.host_label, 64) or 'vps-app-host'}"
    add_entity(host_entity_id, "host", f"{cfg.host_label} VPS host", "openclaw")
    add_entity("control-plane:paperclip", "svc", "Paperclip control plane", "openclaw")
    add_edge("control-plane:paperclip", "runs_on", host_entity_id, "openclaw")

    # 1. STORE: agent-notebook
    notebook_files_scanned = 0
    if cfg.notebook_root.is_dir():
        add_entity("store:agent-notebook", "db", "agent-notebook Obsidian vault mirror", "agent-notebook")
        for rel_dir in NOTEBOOK_ALLOWED:
            base = cfg.notebook_root / rel_dir
            if not base.is_dir():
                continue
            for root_str, dirs, files in os.walk(base):
                dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d not in NOTEBOOK_FORBIDDEN)
                for fn in sorted(files):
                    if not fn.endswith(".md"):
                        continue
                    full = Path(root_str) / fn
                    rel = os.path.relpath(full, cfg.notebook_root)
                    if any(bad in rel for bad in NOTEBOOK_FORBIDDEN):
                        continue
                    try:
                        raw = full.read_bytes()
                    except OSError:
                        continue
                    notebook_files_scanned += 1
                    digest = sha256_bytes(raw)
                    text = raw.decode("utf-8", errors="ignore")
                    fm = parse_frontmatter(text)
                    stem = fn[:-3]
                    is_area = rel.startswith("03-areas/")
                    eid = f"area:{stem}" if is_area else f"note:{fm.get('id') or stem}"
                    kind = "area" if is_area else (fm.get("type") or "note")
                    title = fm.get("title") or next(
                        (ln.lstrip("# ").strip() for ln in text.splitlines() if ln.startswith("# ")),
                        stem,
                    )
                    status = fm.get("status") or "active"
                    recorded = fm.get("updated") or fm.get("created") or fm.get("date")
                    add_entity(eid, kind, title, "agent-notebook", {"path": rel, "status": status})
                    add_edge(eid, "belongs_to", "store:agent-notebook", "agent-notebook")

                    sup_ref = fm.get("supersedes")
                    if sup_ref in ("", "[]", "none", "null"):
                        sup_ref = None
                    add_claim(
                        cid=f"nb-claim:{digest[:16]}:status",
                        subject=eid,
                        predicate="status",
                        obj=status,
                        store="agent-notebook",
                        trust_grade="sourced",
                        evidence_kind="doc",
                        evidence_ref=rel,
                        evidence_sha256=digest,
                        recorded_at=recorded,
                        supersedes=f"note:{sup_ref}" if sup_ref else None,
                    )
                    if sup_ref:
                        add_edge(eid, "supersedes", f"note:{sanitize(sup_ref, 120)}", "agent-notebook")
                    if "superseded" in status.lower():
                        add_claim(
                            cid=f"nb-claim:{digest[:16]}:superseded",
                            subject=eid,
                            predicate="lifecycle",
                            obj=status,
                            store="agent-notebook",
                            trust_grade="sourced",
                            evidence_kind="doc",
                            evidence_ref=rel,
                            evidence_sha256=digest,
                            recorded_at=recorded,
                            supersedes=eid,
                        )
                    dm = DECISION_STATE_RE.search(text)
                    if dm:
                        add_claim(
                            cid=f"nb-claim:{digest[:16]}:decision_state",
                            subject=eid,
                            predicate="decision_state",
                            obj=dm.group(1),
                            store="agent-notebook",
                            trust_grade="sourced",
                            evidence_kind="doc",
                            evidence_ref=rel,
                            evidence_sha256=digest,
                            recorded_at=recorded,
                        )
                    seen_links: set[str] = set()
                    for match in WIKILINK_RE.finditer(text):
                        target = os.path.basename(match.group(1).strip()).removesuffix(".md")
                        if not target or target == stem or target in seen_links:
                            continue
                        seen_links.add(target)
                        target_id = f"note:{target}" if re.fullmatch(r"\d{12,20}", target) else f"area:{target}"
                        add_edge(eid, "references", target_id, "agent-notebook")
                        if len(seen_links) >= 12:
                            break

    # 2. STORE: hermes
    hermes_recall_lines = 0
    hermes_profiles_found: list[str] = []
    holographic_configured = False
    add_entity("store:hermes", "db", "Hermes grounded-recall and holographic memory store", "hermes")
    add_entity("harness:hermes", "svc", "Hermes agent runtime", "hermes")
    add_edge("harness:hermes", "runs_on", host_entity_id, "hermes")
    add_edge("harness:hermes", "reads", "store:agent-notebook", "hermes")
    add_edge("harness:hermes", "writes", "store:hermes", "hermes")

    profiles_dir = cfg.hermes_data_dir / "profiles"
    if profiles_dir.is_dir():
        for prof in sorted(os.listdir(profiles_dir)):
            pdir = profiles_dir / prof
            if not pdir.is_dir():
                continue
            hermes_profiles_found.append(prof)
            peid = f"profile:hermes-{prof}"
            holo_yaml = pdir / "plugins" / "holographic" / "plugin.yaml"
            has_holo = holo_yaml.is_file()
            add_entity(peid, "agent", f"Hermes profile {prof}", "hermes", {"holographic_plugin": has_holo})
            add_edge("harness:hermes", "includes", peid, "hermes")
            if has_holo:
                holographic_configured = True
                hbytes = holo_yaml.read_bytes()
                add_entity(
                    "memory-provider:hermes-holographic",
                    "db",
                    "Hermes Holographic SQLite/FTS5/HRR memory provider",
                    "hermes",
                )
                add_edge(peid, "uses", "memory-provider:hermes-holographic", "hermes")
                add_claim(
                    cid=f"hermes-holo:{prof}",
                    subject=peid,
                    predicate="uses_memory_provider",
                    obj="holographic (SQLite FTS5 + trust scoring + HRR)",
                    store="hermes",
                    trust_grade="measured_live",
                    evidence_kind="probe",
                    evidence_ref=f"hermes/profiles/{prof}/plugins/holographic/plugin.yaml",
                    evidence_sha256=sha256_bytes(hbytes),
                )

    recall_path = cfg.hermes_data_dir / "state" / "grounded-recall" / "default.jsonl"
    if recall_path.is_file():
        raw_lines = recall_path.read_text(encoding="utf-8", errors="ignore").splitlines()
        hermes_recall_lines = len(raw_lines)
        for line in raw_lines[-80:]:
            try:
                row = json.loads(line)
            except Exception:
                continue
            if not isinstance(row, dict):
                continue
            rsha = row.get("sha") or sha256_bytes(line.encode("utf-8"))[:16]
            notes = row.get("notes") or []
            ts = row.get("ts")
            sem = row.get("semantic", "off")
            if notes:
                add_claim(
                    cid=f"hermes-recall:{rsha}",
                    subject="harness:hermes",
                    predicate="recalled_notes",
                    obj=f"{len(notes)} notes via semantic={sem} ({row.get('ms', 0)}ms)",
                    store="hermes",
                    trust_grade="measured_live",
                    evidence_kind="probe",
                    evidence_ref="hermes/state/grounded-recall/default.jsonl",
                    evidence_sha256=sha256_bytes(line.encode("utf-8")),
                    recorded_at=ts,
                )
                for nref in notes[:8]:
                    npath = str(nref).split(":", 1)[0]
                    stem = os.path.basename(npath).removesuffix(".md")
                    target_id = f"area:{stem}" if npath.startswith("03-areas/") else f"note:{stem}"
                    add_edge("harness:hermes", "recalled_from", target_id, "hermes")

    kanban_db = cfg.hermes_data_dir / "kanban.db"
    if kanban_db.is_file():
        try:
            with sqlite3.connect(f"file:{kanban_db}?mode=ro", uri=True) as conn:
                for tid, title, status, prio in conn.execute(
                    "SELECT id, title, status, priority FROM tasks ORDER BY id LIMIT 30"
                ):
                    keid = f"hermes-kanban:{tid}"
                    add_entity(keid, "task", title or str(tid), "hermes", {"status": status})
                    add_edge("harness:hermes", "owns", keid, "hermes")
                    add_claim(
                        cid=f"hermes-kanban-claim:{tid}",
                        subject=keid,
                        predicate="status",
                        obj=f"{status} (priority={prio})",
                        store="hermes",
                        trust_grade="measured_live",
                        evidence_kind="probe",
                        evidence_ref="hermes/kanban.db:tasks",
                        evidence_sha256=sha256_bytes(f"{tid}|{title}|{status}|{prio}".encode("utf-8")),
                    )
        except Exception:
            pass

    state_db = cfg.hermes_data_dir / "state.db"
    if state_db.is_file():
        try:
            with sqlite3.connect(f"file:{state_db}?mode=ro", uri=True) as conn:
                sessions_n = conn.execute("SELECT count(*) FROM sessions").fetchone()[0]
                receipts_n = conn.execute("SELECT count(*) FROM worker_receipts").fetchone()[0]
                rooms_n = conn.execute("SELECT count(*) FROM hosted_rooms").fetchone()[0]
            meta_s = f"sessions={sessions_n}, worker_receipts={receipts_n}, hosted_rooms={rooms_n}"
            add_claim(
                cid="hermes-state:runtime-summary",
                subject="harness:hermes",
                predicate="runtime_telemetry",
                obj=meta_s,
                store="hermes",
                trust_grade="measured_live",
                evidence_kind="probe",
                evidence_ref="hermes/state.db",
                evidence_sha256=sha256_bytes(meta_s.encode("utf-8")),
            )
        except Exception:
            pass

    # 3. STORE: openclaw
    add_entity("store:openclaw", "db", "OpenClaw knowledge vault, memory-wiki, and Paperclip control plane", "openclaw")
    add_entity("harness:openclaw", "svc", "OpenClaw agent runtime", "openclaw")
    add_edge("harness:openclaw", "runs_on", host_entity_id, "openclaw")
    add_edge("harness:openclaw", "reads", "store:agent-notebook", "openclaw")
    add_edge("harness:openclaw", "writes", "store:openclaw", "openclaw")

    paperclip_summary = {"agents": 0, "routines": 0, "issues": 0, "heartbeat_runs": 0}
    if not cfg.skip_paperclip_db:
        try:
            for agent in _psql_json(
                "SELECT id::text, name, role, adapter_type, status FROM agents ORDER BY name",
                cfg.paperclip_container,
                cfg.docker_bin,
            ):
                eid = f"agent:{agent['id']}"
                paperclip_summary["agents"] += 1
                add_entity(
                    eid,
                    "agent",
                    agent["name"],
                    "openclaw",
                    {"role": agent["role"], "adapter": agent["adapter_type"], "status": agent["status"]},
                )
                add_edge("control-plane:paperclip", "manages", eid, "openclaw")
                add_claim(
                    cid=f"paperclip-agent:{agent['id']}:status",
                    subject=eid,
                    predicate="status",
                    obj=f"{agent['status']} ({agent['adapter_type']}, role={agent['role']})",
                    store="openclaw",
                    trust_grade="measured_live",
                    evidence_kind="probe",
                    evidence_ref="paperclip-db:agents",
                    evidence_sha256=sha256_bytes(json.dumps(agent, sort_keys=True).encode("utf-8")),
                )

            for routine in _psql_json(
                "SELECT id::text, title, status, assignee_agent_id::text FROM routines ORDER BY id",
                cfg.paperclip_container,
                cfg.docker_bin,
            ):
                rid = f"routine:{routine['id']}"
                paperclip_summary["routines"] += 1
                add_entity(rid, "routine", routine["title"], "openclaw", {"status": routine["status"]})
                add_edge("control-plane:paperclip", "manages", rid, "openclaw")
                if routine.get("assignee_agent_id"):
                    add_edge(rid, "assigned_to", f"agent:{routine['assignee_agent_id']}", "openclaw")

            for iss in _psql_json(
                "SELECT id::text, identifier, title, status, assignee_agent_id::text FROM issues ORDER BY identifier LIMIT 50",
                cfg.paperclip_container,
                cfg.docker_bin,
            ):
                iid = f"task:{iss['identifier']}"
                paperclip_summary["issues"] += 1
                add_entity(iid, "task", f"{iss['identifier']}: {iss['title']}", "openclaw", {"status": iss["status"]})
                add_edge("control-plane:paperclip", "includes", iid, "openclaw")
                if iss.get("assignee_agent_id"):
                    add_edge(iid, "assigned_to", f"agent:{iss['assignee_agent_id']}", "openclaw")

            hb = _psql_json(
                "SELECT status, count(*)::int AS cnt FROM heartbeat_runs GROUP BY status ORDER BY status",
                cfg.paperclip_container,
                cfg.docker_bin,
            )
            paperclip_summary["heartbeat_runs"] = sum(int(x["cnt"]) for x in hb)
            hb_str = ", ".join(f"{x['status']}={x['cnt']}" for x in hb)
            add_claim(
                cid="paperclip-heartbeat-runs:summary",
                subject="control-plane:paperclip",
                predicate="heartbeat_runs_summary",
                obj=hb_str or "none",
                store="openclaw",
                trust_grade="measured_live",
                evidence_kind="probe",
                evidence_ref="paperclip-db:heartbeat_runs",
                evidence_sha256=sha256_bytes(hb_str.encode("utf-8")),
            )
        except Exception:
            pass

    oc_knowledge_root = cfg.openclaw_data_dir / "knowledge"
    oc_stores = oc_knowledge_root / "stores"
    if oc_stores.is_dir():
        for root_str, dirs, files in os.walk(oc_stores):
            dirs.sort()
            for fn in sorted(files):
                full = Path(root_str) / fn
                if fn.endswith(".md"):
                    try:
                        raw = full.read_bytes()
                    except OSError:
                        continue
                    text = raw.decode("utf-8", errors="ignore")
                    fm = parse_frontmatter(text)
                    rec_id = fm.get("id") or fn[:-3]
                    kind = fm.get("kind") or "claim"
                    title = fm.get("title") or fn[:-3]
                    rev = fm.get("revision") or "1"
                    rel = os.path.relpath(full, oc_knowledge_root)
                    ceid = f"openclaw-record:{rec_id}"
                    add_entity(ceid, kind, title, "openclaw", {"revision": rev})
                    add_edge("harness:openclaw", "asserts", ceid, "openclaw")
                    sup = f"openclaw-record:{rec_id}@rev{int(rev) - 1}" if rev.isdigit() and int(rev) > 1 else None
                    if sup:
                        add_entity(sup, kind, f"{title} (rev {int(rev) - 1})", "openclaw", {"lifecycle": "superseded"})
                        add_edge(ceid, "supersedes", sup, "openclaw")
                    add_claim(
                        cid=f"openclaw-knowledge:{rec_id}:rev{rev}",
                        subject=ceid,
                        predicate="asserts_knowledge",
                        obj=title,
                        store="openclaw",
                        trust_grade="sourced",
                        evidence_kind="doc",
                        evidence_ref=f"openclaw/knowledge/{rel}",
                        evidence_sha256=sha256_bytes(raw),
                        recorded_at=fm.get("updated_at") or fm.get("recorded_at"),
                        supersedes=sup,
                    )
                elif fn == "state.sqlite":
                    store_uuid = os.path.basename(root_str)
                    add_entity(f"openclaw-store:{store_uuid}", "db", f"OpenClaw knowledge store {store_uuid[:8]}", "openclaw")
                    add_edge("store:openclaw", "includes", f"openclaw-store:{store_uuid}", "openclaw")
                    try:
                        with sqlite3.connect(f"file:{full}?mode=ro", uri=True) as conn:
                            hist_count = conn.execute("SELECT count(*) FROM history").fetchone()[0]
                            obs_count = conn.execute("SELECT count(*) FROM observations").fetchone()[0]
                        if hist_count or obs_count:
                            s_val = f"history_revisions={hist_count}, observations={obs_count}"
                            add_claim(
                                cid=f"openclaw-store-stats:{store_uuid}",
                                subject=f"openclaw-store:{store_uuid}",
                                predicate="store_activity",
                                obj=s_val,
                                store="openclaw",
                                trust_grade="measured_live",
                                evidence_kind="probe",
                                evidence_ref=f"openclaw/knowledge/stores/{store_uuid}/state.sqlite",
                                evidence_sha256=sha256_bytes(s_val.encode("utf-8")),
                            )
                    except Exception:
                        pass

    oc_wiki = cfg.openclaw_data_dir / "wiki"
    if oc_wiki.is_dir():
        add_entity("store:openclaw-wiki", "db", "OpenClaw compiled memory-wiki", "openclaw")
        add_edge("store:openclaw", "includes", "store:openclaw-wiki", "openclaw")
        for root_str, dirs, files in os.walk(oc_wiki):
            dirs[:] = sorted(d for d in dirs if not d.startswith("."))
            for fn in sorted(files):
                if not fn.endswith(".md"):
                    continue
                full = Path(root_str) / fn
                rel = os.path.relpath(full, oc_wiki)
                try:
                    raw = full.read_bytes()
                except OSError:
                    continue
                weid = f"openclaw-wiki:{rel[:-3]}"
                title = next(
                    (ln.lstrip("# ").strip() for ln in raw.decode("utf-8", errors="ignore").splitlines() if ln.startswith("# ")),
                    rel[:-3],
                )
                add_entity(weid, "wiki-page", title, "openclaw", {"path": rel})
                add_edge("store:openclaw-wiki", "includes", weid, "openclaw")

    # 4. STORE: c1-facts-db (outbound read-only lab-blind snapshot, D-0046 rule 3)
    c1_meta: dict[str, Any] = {"loaded": False, "boundary": "D-0046-rule-3-lab-blind-outbound-snapshot"}
    if cfg.c1_snapshot_path.is_file():
        with open(cfg.c1_snapshot_path, "r", encoding="utf-8") as fh:
            c1 = json.load(fh)
        c1_meta = {
            "loaded": True,
            "schema": c1.get("schema"),
            "boundary": c1.get("boundary") or "D-0046-rule-3-lab-blind-outbound-snapshot",
            "exported_at": c1.get("exported_at"),
            "source_commits": c1.get("source_commits"),
            "ontology": c1.get("ontology"),
            "c1_live_telemetry": c1.get("c1_live_telemetry"),
            "snapshot_counts": c1.get("counts"),
        }
        add_entity("store:c1-facts-db", "db", "c1 PostgreSQL facts-db + loop-engine ontology store", "c1-facts-db")
        add_entity("svc:loop-engine", "svc", "Central Hub c1 loop-engine", "c1-facts-db")
        add_edge("svc:loop-engine", "reads", "store:c1-facts-db", "c1-facts-db")
        add_edge("svc:loop-engine", "writes", "store:c1-facts-db", "c1-facts-db")

        for ent in c1.get("entities", []):
            add_entity(
                ent["id"],
                ent.get("kind", "entity"),
                ent.get("label", ent["id"]),
                "c1-facts-db",
                {"created_at": ent.get("created_at")},
            )
            add_edge(ent["id"], "belongs_to", "store:c1-facts-db", "c1-facts-db")

        for fact in c1.get("facts", []):
            add_claim(
                cid=f"c1-{fact['id']}",
                subject=fact["subject"],
                predicate=fact["predicate"],
                obj=fact["object"],
                store="c1-facts-db",
                trust_grade=fact.get("trust_grade", "sourced"),
                evidence_kind="doc",
                evidence_ref=fact.get("evidence_ref") or fact.get("evidence_id") or "c1-facts-db",
                evidence_sha256=fact.get("evidence_sha256")
                or sha256_bytes(json.dumps(fact, sort_keys=True).encode("utf-8")),
                recorded_at=fact.get("recorded_at"),
                supersedes=fact.get("superseded_by"),
            )
            if fact.get("predicate") in REL_PREDS:
                add_edge(fact["subject"], fact["predicate"], fact["object"], "c1-facts-db")

    entities_out = [entities_by_id[k] for k in sorted(entities_by_id)]
    claims_out = [claims_by_id[k] for k in sorted(claims_by_id)]
    edges_out = [
        {"source": s, "predicate": p, "target": t, "source_store": st}
        for (s, p, t, st) in sorted(edges_set)
    ]
    stores_connected = sorted(k for k, v in store_stats.items() if v["entities"] > 0 or v["claims"] > 0)

    canonical_payload = {
        "schema": "interoperable-context.org/v1+arxiv-2608.21156v2+central-hub-ontology/v2",
        "stores_connected": stores_connected,
        "store_stats": store_stats,
        "counts": {
            "entities": len(entities_out),
            "claims": len(claims_out),
            "edges": len(edges_out),
            "supersessions": sum(v["supersessions"] for v in store_stats.values()),
        },
        "entities": entities_out,
        "claims": claims_out,
        "edges": edges_out,
    }
    content_sha256 = sha256_bytes(json.dumps(canonical_payload, sort_keys=True).encode("utf-8"))

    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    bundle = {
        **canonical_payload,
        "generated_at": now,
        "graph_content_sha256": content_sha256,
        "c1_boundary": c1_meta.get("boundary"),
        "c1_snapshot": {k: v for k, v in c1_meta.items() if k != "boundary"},
        "hermes_metadata": {
            "profiles": hermes_profiles_found,
            "grounded_recall_entries": hermes_recall_lines,
            "holographic_configured": holographic_configured,
        },
        "paperclip_metadata": paperclip_summary,
        "agent_notebook_files_scanned": notebook_files_scanned,
    }

    json_path = cfg.out_dir / "interoperable-context.json"
    _atomic_write_text(json_path, json.dumps(bundle, indent=2) + "\n")

    summary = {
        k: bundle[k]
        for k in (
            "schema",
            "generated_at",
            "graph_content_sha256",
            "stores_connected",
            "store_stats",
            "counts",
            "c1_boundary",
            "hermes_metadata",
            "paperclip_metadata",
            "agent_notebook_files_scanned",
        )
    }
    summary_path = cfg.out_dir / "summary.json"
    _atomic_write_text(summary_path, json.dumps(summary, indent=2) + "\n")

    md_lines = [
        f"# Central Hub Interoperable Context Ontology Graph ({now})",
        "",
        f"- **Schema:** `{bundle['schema']}`",
        f"- **Content SHA-256:** `{content_sha256}`",
        f"- **Stores unified ({len(stores_connected)}/4):** `{', '.join(stores_connected)}`",
        f"- **Totals:** `{len(entities_out)}` entities, `{len(claims_out)}` claims, `{len(edges_out)}` edges, `{bundle['counts']['supersessions']}` supersession links",
        "- **Lab-Blind Boundary (`D-0046` rule 3):** `c1-facts-db` ingested via outbound read-only snapshot; zero c1 credentials on VPS.",
        "",
        "## Store Breakdown",
        "",
        "| Store | Entities | Claims | Edges | Supersessions |",
        "|---|---:|---:|---:|---:|",
    ]
    for st in stores_connected:
        s = store_stats[st]
        md_lines.append(f"| `{st}` | {s['entities']} | {s['claims']} | {s['edges']} | {s['supersessions']} |")
    md_lines.append("")
    md_lines.append("## Live Paperclip Control-Plane Agents")
    for ent in entities_out:
        if ent["kind"] == "agent" and "openclaw" in ent["source_stores"]:
            md_lines.append(
                f"- **{ent['label']}** (`{ent.get('adapter', '')}`, `{ent.get('role', '')}`, status=`{ent.get('status', '')}`)"
            )
    md_lines.append("")

    md_path = cfg.out_dir / "INTEROPERABLE_CONTEXT.md"
    _atomic_write_text(md_path, "\n".join(md_lines))

    for target in cfg.sync_targets:
        target.path.mkdir(parents=True, exist_ok=True)
        for src_f, name in (
            (json_path, "interoperable-context.json"),
            (summary_path, "summary.json"),
            (md_path, "INTEROPERABLE_CONTEXT.md"),
        ):
            shutil.copy2(src_f, target.path / name)
        if target.owner and os.geteuid() == 0:
            if not SAFE_OWNER_RE.fullmatch(target.owner):
                raise ValueError(f"invalid chown target: {target.owner!r}")
            subprocess.run(["chown", "-R", target.owner, str(target.path)], check=True)

    return bundle


def _parse_sync_target(spec: str) -> SyncTarget:
    parts = spec.split(":")
    if len(parts) == 1:
        return SyncTarget(path=Path(parts[0]))
    if len(parts) == 3:
        owner = f"{parts[1]}:{parts[2]}"
        if not SAFE_OWNER_RE.fullmatch(owner):
            raise ValueError(f"invalid sync target owner: {owner!r}")
        return SyncTarget(path=Path(parts[0]), owner=owner)
    raise ValueError("sync-target must be PATH or PATH:USER:GROUP")


def main(argv: list[str] | None = None) -> int:
    default_out = os.environ.get("INTEROPERABLE_CONTEXT_OUT_DIR", "/srv/interoperable-context")
    default_host = os.environ.get("INTEROPERABLE_CONTEXT_HOST") or socket.gethostname() or "vps-app-host"

    parser = argparse.ArgumentParser(description="Sync Interoperable Context Ontology Graph across VPS harnesses")
    parser.add_argument("--host-label", default=default_host, help="Host entity label")
    parser.add_argument("--out-dir", default=default_out, help="Output bundle directory")
    parser.add_argument(
        "--notebook-root",
        default=os.environ.get("INTEROPERABLE_CONTEXT_NOTEBOOK_ROOT", "/srv/agent-notebook-mirror"),
        help="Read-only agent-notebook mirror directory",
    )
    parser.add_argument(
        "--c1-snapshot",
        default=os.environ.get("INTEROPERABLE_CONTEXT_C1_SNAPSHOT", ""),
        help="Path to outbound c1-facts-db-snapshot.json",
    )
    parser.add_argument(
        "--hermes-data-dir",
        default=os.environ.get("INTEROPERABLE_CONTEXT_HERMES_DATA_DIR", "/home/hermes/data"),
        help="Hermes data directory",
    )
    parser.add_argument(
        "--openclaw-data-dir",
        default=os.environ.get("INTEROPERABLE_CONTEXT_OPENCLAW_DATA_DIR", "/home/openclaw/data"),
        help="OpenClaw data directory",
    )
    parser.add_argument(
        "--paperclip-container",
        default=os.environ.get("INTEROPERABLE_CONTEXT_PAPERCLIP_CONTAINER", "paperclip-db"),
        help="Paperclip PostgreSQL container name",
    )
    parser.add_argument("--docker-bin", default=os.environ.get("INTEROPERABLE_CONTEXT_DOCKER_BIN", "docker"))
    parser.add_argument("--skip-paperclip-db", action="store_true", help="Skip docker exec paperclip-db query")
    parser.add_argument(
        "--sync-target",
        action="append",
        default=[],
        help="Repeatable PATH or PATH:USER:GROUP destination for read-only bundle copies",
    )
    parser.add_argument(
        "--no-default-sync-targets",
        action="store_true",
        help="Do not copy bundles into default Hermes/OpenClaw knowledge folders",
    )
    args = parser.parse_args(argv)

    out_dir = Path(args.out_dir)
    c1_snapshot = Path(args.c1_snapshot) if args.c1_snapshot else out_dir / "sources" / "c1-facts-db-snapshot.json"
    hermes_dir = Path(args.hermes_data_dir)
    openclaw_dir = Path(args.openclaw_data_dir)

    if args.sync_target:
        targets = tuple(_parse_sync_target(spec) for spec in args.sync_target)
    elif args.no_default_sync_targets:
        targets = ()
    else:
        default_targets: list[SyncTarget] = []
        if hermes_dir.is_dir():
            default_targets.append(SyncTarget(hermes_dir / "knowledge" / "interoperable-context", "hermes:hermes"))
        if openclaw_dir.is_dir():
            default_targets.append(SyncTarget(openclaw_dir / "knowledge" / "interoperable-context", "openclaw:openclaw"))
        targets = tuple(default_targets)

    cfg = SyncConfig(
        host_label=args.host_label,
        out_dir=out_dir,
        notebook_root=Path(args.notebook_root),
        c1_snapshot_path=c1_snapshot,
        hermes_data_dir=hermes_dir,
        openclaw_data_dir=openclaw_dir,
        paperclip_container=args.paperclip_container,
        docker_bin=args.docker_bin,
        skip_paperclip_db=args.skip_paperclip_db,
        sync_targets=targets,
    )
    bundle = sync_context(cfg)
    sys.stdout.write(
        f"interoperable_context_sync=ok stores={','.join(bundle['stores_connected'])} "
        f"entities={bundle['counts']['entities']} claims={bundle['counts']['claims']} "
        f"edges={bundle['counts']['edges']} supersessions={bundle['counts']['supersessions']} "
        f"sha256={bundle['graph_content_sha256'][:16]}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
