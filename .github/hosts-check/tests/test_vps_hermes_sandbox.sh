#!/usr/bin/env bash
# The native Hermes build (runbook hermes-orchestration-and-sandboxes.md), run for real against stand-ins:
#  (a) the declarative files: seven distributions (default, architect, builder, verifier, ops, researcher, curator)
#      with Mem0 OSS on default, architect, ops, researcher and curator and memory.provider "" on builder and verifier, each mem0 profile's
#      mem0.json (mode oss, its own collection on the internal hermes-qdrant server, OmniRoute, no key), the guard hook, bubblewrap and the
#      read-only/read-write split; old profiles ship
#      all seven profiles ship a promoted SOUL.md, the six specialists also ship a SOUL.md.proposed with "## Ask first"
#      (default ships none); each profile declares the keyless parallel web backend and bubblewrap memory_mb 2048;
#      hermes-pack.yaml pins every catalog plugin to a 40-character SHA (including mem0 for default, architect, ops, researcher and curator),
#      keeps the unlicensed and replaced plugins absent, and disables the cloud browser plugins only when they are
#      enabled; Compose binds sandbox-work; Hermes has no OPENAI_BASE_URL anywhere.
#  (b) files/hermes-native-build.py with a `docker` stand-in that runs each container step on this machine and a
#      `hermes` stand-in: it installs the six named profiles from their distributions, sets default's keys, seeds the
#      curated skills, removes plugin symlinks and absent plugins, installs each plugin at its pin, re-syncs the
#      dependency environment once, and changes nothing on a second run.
#  (c) the role's "Hold every Hermes profile in the bubblewrap sandbox" task: no plugin symlink is made (an old one is
#      removed and the plugin installed natively at its pin), default and verifier get the read-only artifact binds,
#      only builder gets /opt/data/workspace read-write, every profile gets the agent-notebook read-only, the result
#      equals each distribution's binds, a second run changes nothing, and nothing is followed through a symlink.
#  (d) vps-apply's hermes_sandbox_proof and vps-backup proofs.
# Usage: .github/hosts-check/tests/test_vps_hermes_sandbox.sh   (needs python3 with PyYAML)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
repo=$(pwd -P) || exit 1

# A private scratch directory for this run. mktemp is a separate command so a
# failure cannot become `cd ""` (bash stays in the current directory) and the
# cleanup path cannot become this worktree. pwd -P drops a symlink in the temp
# root (macOS /var). The caller arms cleanup only after this prints a path.
private_mode() {
  mode=$(stat -c '%a' "$1" 2>/dev/null) || mode=$(stat -f '%OLp' "$1") || return 1
  printf '%s\n' "$mode"
}
private_id() {
  id=$(stat -c '%d:%i' "$1" 2>/dev/null) || id=$(stat -f '%d:%i' "$1") || return 1
  printf '%s\n' "$id"
}
discard_failed_scratch() {
  repo_path=$1
  scratch=$2
  [ -n "${scratch}" ] || return 0
  [ "${scratch}" != "/" ] || return 0
  [ "${scratch}" != "${repo_path}" ] || return 0
  [ -L "${scratch}" ] && return 0
  [ -d "${scratch}" ] || return 0
  case "$(basename "${scratch}")" in
    tmp.????????*) ;;
    *) return 0 ;;
  esac
  rm -rf -- "${scratch:?}"
}
acquire_private_scratch() {
  repo_path=$1
  scratch=
  case "${repo_path}" in
    /*) ;;
    *) return 1 ;;
  esac
  scratch=$(mktemp -d) || return 1
  case "${scratch}" in
    /*) ;;
    *) discard_failed_scratch "${repo_path}" "${scratch}"; return 1 ;;
  esac
  if [ -L "${scratch}" ] || [ ! -d "${scratch}" ] || [ "${scratch}" = "/" ] || [ "${scratch}" = "${repo_path}" ]; then
    discard_failed_scratch "${repo_path}" "${scratch}"
    return 1
  fi
  resolved=$(cd "${scratch}" && pwd -P) || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  case "${resolved}" in
    ""|/) discard_failed_scratch "${repo_path}" "${scratch}"; return 1 ;;
    "${repo_path}"|"${repo_path}"/*) discard_failed_scratch "${repo_path}" "${scratch}"; return 1 ;;
  esac
  if [ -L "${resolved}" ] || [ ! -d "${resolved}" ]; then
    discard_failed_scratch "${repo_path}" "${scratch}"
    return 1
  fi
  scratch_id=$(private_id "${scratch}") || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  resolved_id=$(private_id "${resolved}") || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  [ "${scratch_id}" = "${resolved_id}" ] || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  mode=$(private_mode "${resolved}") || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  [ "${mode}" = "700" ] || [ "${mode}" = "0700" ] || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  temp_root=${TMPDIR:-/tmp}
  temp_root=${temp_root%/}
  if [ -z "${temp_root}" ] || [ "${temp_root}" = "/" ] || [ ! -d "${temp_root}" ]; then
    discard_failed_scratch "${repo_path}" "${scratch}"
    return 1
  fi
  temp_phys=$(cd "${temp_root}" && pwd -P) || { discard_failed_scratch "${repo_path}" "${scratch}"; return 1; }
  case "${resolved}" in
    "${temp_phys}"/*) ;;
    *) discard_failed_scratch "${repo_path}" "${scratch}"; return 1 ;;
  esac
  printf '%s\n' "${resolved}"
}
cleanup_private_scratch() {
  case "${t-}" in
    ""|/) return 0 ;;
    "${repo}"|"${repo}"/*) return 0 ;;
  esac
  [ -n "${t-}" ] || return 0
  [ -L "${t}" ] && return 0
  [ -d "${t}" ] || return 0
  case "$(basename "${t}")" in
    tmp.????????*) ;;
    *) return 0 ;;
  esac
  rm -rf -- "${t:?}"
}
if [ "${1:-}" = "--scratch-selftest" ]; then
  resolved=$(acquire_private_scratch "${2:?}") || exit 1
  printf '%s\n' "${resolved}"
  exit 0
fi
t=$(acquire_private_scratch "${repo}") || {
  printf '%s\n' "private scratch was not created; refusing to continue" >&2
  exit 1
}
trap cleanup_private_scratch EXIT
python3 -I - hosts/ansible/roles/vps_app_host hosts/vps-apps "$t" <<'P'
import importlib.machinery, importlib.util, json, os, re, subprocess, sys
from pathlib import Path

import yaml

role, apps, t = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
fail = 0
def check(cond, msg, detail=""):
    global fail
    if cond:
        print(f"ok   {msg}")
    else:
        fail = 1
        print(f"FAIL {msg}: {detail}")
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(mod)
    return mod

NB, GO, WS, CWD = "/opt/hermes-ro/agent-notebook", "/opt/hermes-ro/graphify-out", "/opt/data/workspace", "/var/tmp/hermes-sandbox-work"
PROFILES = ("default", "architect", "builder", "verifier", "ops", "researcher", "curator")
NEW_PROFILES = ("architect", "researcher", "curator")
MEM0_PROFILES = ("default", "architect", "ops", "researcher", "curator")
CLAUDE_PROFILES = ("default", "architect", "verifier")
defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
hermes_dir = apps / "hermes"
dist = {p: yaml.safe_load((hermes_dir / "profiles" / p / "config.yaml").read_text()) for p in PROFILES}
pack = yaml.safe_load((hermes_dir / "hermes-pack.yaml").read_text())

# (a) The declarative files.
check(sorted(p.name for p in (hermes_dir / "profiles").iterdir()) == sorted(PROFILES),
      "exactly seven profiles: default, architect, builder, verifier, ops, researcher, curator")
for p, doc in dist.items():
    man = yaml.safe_load((hermes_dir / "profiles" / p / "distribution.yaml").read_text())
    bw = doc["plugins"]["entries"]["bubblewrap"]
    hook = doc["hooks"]["pre_tool_call"][0]
    pdir = hermes_dir / "profiles" / p
    soul = pdir / "SOUL.md"
    proposal = pdir / "SOUL.md.proposed"
    if p == "default":
        proposal_ok = not proposal.exists()
    else:
        ptext = proposal.read_text() if proposal.is_file() else ""
        proposal_ok = (proposal.is_file() and ptext.startswith(soul.read_text() + "\n## Ask first") and
                       "## Ask first" in ptext and "approval" in ptext.lower() and
                       f"# Central Hub {p}" in ptext and "## Ask first" not in soul.read_text())
    persona_ok = soul.is_file() and soul.stat().st_size > 200 and proposal_ok
    if p == "default":
        persona_ok = persona_ok and all(n in soul.read_text() for n in ("architect", "builder", "verifier", "ops", "researcher", "curator"))
        version_ok = man.get("version") == "1.3.0"
    elif p in NEW_PROFILES:
        version_ok = man.get("version") == "1.0.0"
    else:
        version_ok = True
    mem_ok = doc["memory"] == {"provider": "mem0" if p in MEM0_PROFILES else ""}
    check(man["name"] == p and man["license"] == "MIT" and version_ok and persona_ok and
          mem_ok and doc["terminal"] == {"backend": "bubblewrap", "cwd": CWD} and
          bw["enabled"] is True and bw["settings"]["home_default_deny"] == "all" and
          hook["command"] == "/opt/data/hooks/central_hub_guard.sh" and hook["fail_closed"] is True and
          doc["hooks_auto_accept"] is True and doc["auxiliary"]["compression"] == {"provider": "omniroute", "model": "openrouter/deepseek/deepseek-v4.1-flash-1214", "timeout": 120} and
          not any(f.is_symlink() for f in pdir.rglob("*")),
          f"{p}: declared memory provider, OmniRoute compression, bubblewrap deny-all, the fail-closed guard, a persona file, no symlink")
web_decl = {"backend": "parallel", "search_backend": "parallel", "extract_backend": "parallel",
            "keyless_fallback": True, "keyless_rescue": True}
check(all(dist[p].get("web") == web_decl and
          dist[p]["plugins"]["entries"]["bubblewrap"]["settings"].get("memory_mb") == 2048 and
          dist[p].get("security", {}).get("protected_instruction_files") is not False
          for p in PROFILES),
      "all seven profiles declare the keyless parallel web backend, bubblewrap memory_mb 2048 and never disable protected_instruction_files",
      {p: (d.get("web"), d["plugins"]["entries"]["bubblewrap"]["settings"].get("memory_mb")) for p, d in dist.items()})
binds = {p: d["plugins"]["entries"]["bubblewrap"]["settings"]["binds"] for p, d in dist.items()}
RO_PROFILES = ("default", "architect", "verifier", "ops", "researcher", "curator")
check([b for b in binds["builder"] if not b["readonly"]] == [{"src": WS, "readonly": False}] and
      all(b["readonly"] for p in RO_PROFILES for b in binds[p]) and
      all(b["src"].startswith("/opt/hermes-ro/") for p in binds for b in binds[p] if b["readonly"]) and
      all({"src": NB, "readonly": True} in binds[p] for p in binds) and
      all({"src": GO, "readonly": True} in binds[p] for p in binds) and binds["ops"] == binds["verifier"] and
      all(binds[p] == binds["verifier"] for p in ("architect", "researcher", "curator")),
      "only builder has a read-write bind (the workspace); every profile reads agent-notebook, graphify-out and artifact binds read-only under /opt/hermes-ro/", binds)
BWRAP_PROFILE = {"default": "restricted", "architect": "restricted", "verifier": "restricted",
                 "curator": "restricted", "builder": "workspace", "ops": "network", "researcher": "network"}
check({p: d["plugins"]["entries"]["bubblewrap"]["settings"].get("profile") for p, d in dist.items()} == BWRAP_PROFILE,
      "each profile locks its bubblewrap network/cwd isolation profile: restricted, workspace on builder, network on ops/researcher",
      {p: d["plugins"]["entries"]["bubblewrap"]["settings"].get("profile") for p, d in dist.items()})
check(all((d.get("security") or {}).get("protected_instruction_files") is not False for d in dist.values()),
      "every profile keeps security.protected_instruction_files enabled")
fast_ds = {"provider": "omniroute", "default": "openrouter/deepseek/deepseek-v4.1-flash-1214"}
ds = {"provider": "omniroute", "model": "openrouter/deepseek/deepseek-v4.1-flash-1214"}
claude_p, codex_fb, grok = "claude-subscription-directsdk-experimental", {"provider": "openai-codex", "model": "gpt-6-sol"}, {"provider": "xai-oauth", "model": "grok-4.7"}
brain = {"provider": "google-ai-ultra", "default": "gemini-4-neon"}
check(all(dist[p]["model"] == brain and
          dist[p]["fallback_model"] == [codex_fb, ds, grok]
          for p in ("default", "architect")) and
      dist["verifier"]["model"] == {"provider": claude_p, "default": "sonnet"} and
      dist["verifier"]["fallback_model"] == [codex_fb, grok] and
      all(dist[p]["fallback_model"] == [grok] for p in ("builder", "ops", "researcher", "curator")) and
      all(item.get("model") != "local-first" and item.get("default") != "local-first"
          for d in dist.values() for item in (d.get("fallback_model") or [])),
      "each profile has its exact primary model and remote-only failover chain",
      {p: (d["model"], d["fallback_model"]) for p, d in dist.items()})
check(all(d["goals"] == {"max_turns": 150} and d["loops"] == {"max_ticks": 0} and d["compression"] == {"max_attempts": 6} and
          d["tool_output"] == {"max_bytes": 200000} and d["agent"] == {"gateway_timeout": 3600, "max_turns": 150} and
          d["context"] == {"engine": "lcm-x"} and d["plugins"]["entries"]["hermes-lcm-x"] == {"enabled": True} and
          (d["plugins"]["entries"].get("claude-subscription-directsdk-experimental") == ({"enabled": True} if p in CLAUDE_PROFILES else None))
          for p, d in dist.items()),
      "every profile has the raised limits and the LCM-X engine; the Claude subscription plugin is on default, architect and verifier only")
dd = dist["default"]
check(dd["hosted_rooms"]["discussion"] == {"max_rounds": 6, "max_messages": 30} and
      dd["gateway"] == {"bot_loop_guard": {"max_events": 60, "max_hops": 8}, "api_server": {"max_concurrent_runs": 24}} and
      {k: v for k, v in dd["delegation"].items() if k.startswith(("max", "oneshot"))} ==
      {"max_concurrent_children": 16, "max_spawn_depth": 2, "oneshot_max_children": 10, "max_summary_chars": 48000} and
      (dd["kanban"]["max_in_progress_per_profile"], dd["kanban"]["failure_limit"], dd["kanban"]["max_in_progress"],
       dd["kanban"]["dispatch_interval_seconds"]) == (2, 3, 2, 10),
      "default has the raised group chat, gateway, delegation and Kanban limits", dd)
check(
      dist["builder"]["model"] == fast_ds and dist["ops"]["model"] == fast_ds and
      dist["researcher"]["model"] == fast_ds and dist["curator"]["model"] == fast_ds and
      dist["default"]["delegation"]["backend"] == "profile_routes" and
      [r["name"] for r in dist["default"]["delegation"]["backends"]["profile_routes"]["profiles"]] ==
      ["architect", "builder", "verifier", "ops", "researcher", "curator"] and
      all("delegation" not in dist[p] for p in PROFILES if p != "default"),
      "default routes to all six; builder/ops/researcher/curator use OmniRoute DeepSeek; verifier is another family than the rest")
omni = {"api": "http://omniroute-llm:20128/v1", "key_env": "OPENAI_API_KEY", "transport": "chat_completions",
        "default_model": "openrouter/deepseek/deepseek-v4.1-flash-1214",
        "models": {"local-first": {}, "openrouter/deepseek/deepseek-v4.1-flash-1214": {}}}
check(all(d["providers"]["omniroute"] == omni and
          "mcp_servers" not in d
          for d in dist.values()),
      "every profile declares OmniRoute v12 with a remote default model; local-first stays catalog-only; hub-mcp stays out of git (D-0013)")
for skill in ("hermes-self-engineering", "ops-sre-diagnostics", "memory-benchmarking"):
    fm = yaml.safe_load((hermes_dir / "skills" / skill / "SKILL.md").read_text().split("---", 2)[1])
    check(fm["license"] == "MIT" and fm["platforms"] == ["linux", "macos", "windows"] and
          len(fm["description"]) <= 60 and str(fm["description"]).endswith("."),
          f"{skill}: MIT, linux/macos/windows, description within 60 characters", fm.get("description"))
check(yaml.safe_load((hermes_dir / "skill-audiences.yaml").read_text()) ==
      {"ops-sre-diagnostics": ["ops"], "memory-benchmarking": ["researcher", "curator"],
       "give-me-confidence": ["default", "architect", "ops"],
       "prompt-context-compiler": ["default", "architect"]},
      "skill-audiences.yaml scopes ops-sre-diagnostics, memory-benchmarking, give-me-confidence and prompt-context-compiler")
check(yaml.safe_load((hermes_dir / "plugin-audiences.yaml").read_text()) ==
      {"profile-lab": ["default"], "zz-google-ultra-allowance-fallback": ["default", "architect"]},
      "profile-lab stays default-only; the Google Ultra allowance overlay goes to default and architect")
health = json.loads((hermes_dir / "profiles/ops/cron/jobs.json").read_text())["jobs"][0]
check(health["id"] == "ops-sre-health" and health["enabled"] is False and health["state"] == "paused" and
      health["schedule"] == "0 */6 * * *" and health["skill"] == "ops-sre-diagnostics",
      "ops ships a paused SRE diagnostics health routine at 0 */6 * * *", health)
ops_skill = (hermes_dir / "skills/ops-sre-diagnostics/SKILL.md").read_text()
check("0 */6 * * *" in ops_skill and "*/30 * * * *" not in ops_skill and "paused" in ops_skill,
      "ops-sre-diagnostics skill documents the 0 */6 * * * paused schedule")
decl = "\n".join(p.read_text() for p in hermes_dir.rglob("*") if p.is_file() and "__pycache__" not in p.parts and p.suffix != ".pyc")
check("gemini-4-" + "carbon" not in decl, "no Hermes file names the banned Gemini model")
check("OPENAI_BASE_URL" not in decl and ".ts.net" not in decl and
      not re.search(r"\b(?:10|100)\.\d{1,3}\.\d{1,3}\.\d{1,3}\b", decl),
      "Hermes declarative files name no private address, tailnet name, or OPENAI_BASE_URL")
refs = {p["dir"]: p for p in pack["plugins"]}
check(all(re.fullmatch(r"[0-9a-f]{40}", p["ref"]) for p in pack["plugins"]) and
      set(pack["absent"]) >= {"holographic", "grounded-recall", "hermes-app-push", "hermes-app-widgets", "qqbot", "weixin"} and
      not set(refs) & set(pack["absent"]) and
      {d for d, p in refs.items() if "verifier" in p["profiles"]} == {"bubblewrap", "hermes-security", "hermes-lcm-x", "claude-subscription-directsdk-experimental"} and
      {d for d, p in refs.items() if "ops" in p["profiles"]} == {"bubblewrap", "hermes-security", "mem0", "hermes-lcm-x"} and
      {d for d, p in refs.items() if "architect" in p["profiles"]} == {"bubblewrap", "hermes-security", "mem0", "hermes-lcm-x", "claude-subscription-directsdk-experimental"} and
      {d for d, p in refs.items() if "researcher" in p["profiles"]} == {"bubblewrap", "hermes-security", "mem0", "hermes-lcm-x"} and
      {d for d, p in refs.items() if "curator" in p["profiles"]} == {"bubblewrap", "hermes-security", "memory-wiki", "mem0", "hermes-lcm-x"} and
      {d for d, p in refs.items() if "builder" in p["profiles"]} == {"bubblewrap", "hermes-security", "write-gate", "hermes-lcm-x"} and
      {d for d, p in refs.items() if "default" in p["profiles"]} == {"bubblewrap", "hermes-security", "write-gate",
                                                                    "advanced-delegation", "memory-wiki", "bot-forge", "mem0",
                                                                    "hermes-lcm-x", "claude-subscription-directsdk-experimental"} and
      pack.get("version") == "1.5.0" and
      refs["hermes-lcm-x"] == {"repo": "electricsheephq/lcm-x", "ref": "7701a91e07567420dba987f2759ff78ffe1f8ea4",
                               "subdir": "plugin", "catalog": "hermes-lcm-x", "dir": "hermes-lcm-x", "profiles": list(PROFILES)} and
      refs["claude-subscription-directsdk-experimental"] == {
          "repo": "NousResearch/hermes-official-plugins", "ref": "53b5b5b543e65c27c110bb985a7b36117d85274e",
          "subdir": "claude-subscription-directsdk", "catalog": "claude-subscription-directsdk",
          "dir": "claude-subscription-directsdk-experimental", "profiles": list(CLAUDE_PROFILES)} and
      refs["bot-forge"] == {"repo": "BkashJEE/hermes-bot-forge", "ref": "b313916b25aa631af7b473cd0ac1d72737b0aa72",
                            "catalog": "bot-forge", "dir": "bot-forge", "profiles": ["default"]} and
      refs["mem0"] == {"repo": "mem0ai/mem0", "ref": "43849c6e9d4d773b83a8144b6373aedc67241a5d",
                       "subdir": "integrations/hermes-plugin-mem0", "catalog": "mem0", "dir": "mem0",
                       "profiles": ["default", "architect", "ops", "researcher", "curator"]} and
      {b["name"] for b in pack["bundled"]} == {"security-guidance", "disk-cleanup"} and
      all(set(b["profiles"]) >= set(PROFILES) for b in pack["bundled"]) and
      pack["disabled_bundled"] == ["browser-browseruse", "browser-browserbase", "browser-firecrawl"],
      "every plugin is pinned to a 40-character SHA, per profile, mem0 only on default/architect/ops/researcher/curator, and the absent set is removed", refs)
for p in MEM0_PROFILES:
    raw = (hermes_dir / "profiles" / p / "mem0.json").read_text()
    cfg = json.loads(raw)
    check(cfg.get("mode") == "oss" and cfg.get("agent_id") == p and
          cfg["oss"]["llm"]["provider"] == "openai" and
          cfg["oss"]["llm"]["config"]["openai_base_url"] == "http://omniroute-llm:20128/v1" and
          cfg["oss"]["embedder"]["provider"] == "openai" and
          cfg["oss"]["embedder"]["config"]["openai_base_url"] == "http://omniroute-llm:20128/v1" and
          cfg["oss"]["embedder"]["config"].get("embedding_dims") == 1024 and
          cfg["oss"]["vector_store"]["provider"] == "qdrant" and
          cfg["oss"]["vector_store"]["config"] == {"host": "hermes-qdrant", "port": 6333, "collection_name": f"hermes_{p}",
                                                   "embedding_model_dims": 1024} and
          '"api_key"' not in raw and "MEM0_API_KEY" not in raw and "MEM0_HOST" not in raw and '"url"' not in raw and type(cfg["oss"]["vector_store"]["config"]["port"]) is int,
          f"{p}: mem0.json is mode oss with OmniRoute LLM/embedder, its own collection on hermes-qdrant and no cloud key/host", cfg)
check(all(not (hermes_dir / "profiles" / p / "mem0.json").exists() for p in PROFILES if p not in MEM0_PROFILES),
      "builder and verifier ship no mem0.json and stay on the built-in memory baseline")
check(all(dist[p]["auxiliary"].get("memory_query_rewrite") ==
          {"provider": "omniroute", "model": "openrouter/deepseek/deepseek-v4.1-flash-1214", "timeout": 8}
          for p in MEM0_PROFILES),
      "every mem0 profile declares auxiliary.memory_query_rewrite on OmniRoute DeepSeek (timeout 8)")
compose = yaml.safe_load((apps / "compose.yaml").read_text())
check("${HERMES_HOME:?}/sandbox-work:/var/tmp/hermes-sandbox-work" in compose["services"]["hermes"]["volumes"],
      "Compose binds ~hermes/sandbox-work at the sandbox cwd")
check(compose["services"]["hermes"]["environment"].get("HERMES_WRITE_SAFE_ROOT") == "/opt/data:/var/tmp/hermes-sandbox-work",
      "Compose adds only the mounted sandbox cwd to HERMES_WRITE_SAFE_ROOT",
      compose["services"]["hermes"]["environment"].get("HERMES_WRITE_SAFE_ROOT"))
units = yaml.safe_load((role / "tasks/units.yml").read_text())
need = next(x for x in units if x.get("name") == "The names each app needs in its secrets file")
check(need["ansible.builtin.set_fact"]["vps_app_host_required_names"]["hermes"] == ["OPENAI_API_KEY"],
      "Hermes's start gate needs OPENAI_API_KEY only, no OPENAI_BASE_URL")
apply_ = load("vps_apply", role / "files/vps-apply.py")
backup = load("vps_backup", role / "files/vps-backup.py")
check("OPENAI_BASE_URL" not in apply_.APP_NAMES["hermes"] and
      apply_.APP_DROPPED["hermes"] == ("OPENAI_BASE_URL", "QDRANT_API_KEY", "QDRANT__SERVICE__API_KEY") and
      "OPENAI_BASE_URL" in apply_.APP_NAMES["openclaw"] and backup.ADDRESS["hermes"][0] is None,
      "vps-apply mints no OPENAI_BASE_URL for Hermes and drops stale OPENAI_BASE_URL/QDRANT* names; vps-backup checks none")
check(defaults["vps_app_host_hermes_network_profiles"] == ["ops", "researcher"] and
      set(apply_.HERMES_SANDBOX_WORKSPACE_PROFILES) == set(defaults["vps_app_host_hermes_workspace_profiles"]) and
      set(apply_.HERMES_SANDBOX_NETWORK_PROFILES) == set(defaults["vps_app_host_hermes_network_profiles"]) and
      {p for p, v in BWRAP_PROFILE.items() if v == "workspace"} == set(apply_.HERMES_SANDBOX_WORKSPACE_PROFILES) and
      {p for p, v in BWRAP_PROFILE.items() if v == "network"} == set(apply_.HERMES_SANDBOX_NETWORK_PROFILES) and
      "default" not in defaults["vps_app_host_hermes_network_profiles"] and
      "default" not in apply_.HERMES_SANDBOX_NETWORK_PROFILES,
      "role defaults, vps-apply proof constants and the seven distributions agree on workspace and network profiles")
glue = (role / "tasks/hermes_host.yml").read_text()
check(all(s in glue for s in ("central_hub_guard.sh", "worktree-pr.sh", "sync-agent-notebook.sh.j2",
                              "hermes-repo-mirror-sync.sh", "hermes-graphify-sync.sh",
                              "hermes-webapp-inspector.service", "hermes_webapp_inspector.py")) and
      "agent-notebook" not in (role / "files/hermes-repo-mirror-sync.sh").read_text().split("\nset -euo pipefail", 1)[1],
      "the guard, worktree-pr.sh, notebook/mirror/graphify syncs are codified, the inspector removed, no notebook clone in the mirror")
check(defaults["vps_app_host_hermes_graphify_sync_enabled"] is True and
      defaults["vps_app_host_qdrant_snapshot_path"] == "/usr/local/sbin/hermes-qdrant-snapshot" and
      "hermes-qdrant-snapshot.py" in (role / "tasks/main.yml").read_text(),
      "graphify sync defaults enabled true and hermes-qdrant-snapshot is installed root-only via tasks/main.yml")
gsync = (role / "files/hermes-graphify-sync.sh").read_text()
gsync_path = t / "gsync.sh"
gsync_path.write_text(gsync)
check(subprocess.run(["bash", "-n", str(gsync_path)]).returncode == 0 and
      "env -i" in gsync and "PATH=/usr/local/bin:/usr/bin:/bin" in gsync and "HOME=/tmp" in gsync and
      "OPENAI_API_KEY" not in gsync and "O_NOFOLLOW" in gsync and "O_EXCL" in gsync and "os.replace" in gsync and
      "--no-links" in gsync and "--exclude=.git" in gsync and
      "graphify-out" in gsync and "check_no_symlink_chain" in gsync,
      "hermes-graphify-sync.sh parses, uses env -i allowlist, excludes .git/symlinks, and publishes via O_NOFOLLOW + os.replace")
check("Look for the Graphify sync timer unit when disabled" in glue and
      "The Graphify sync timer stopped and disabled when opt-in is false" in glue,
      "hermes_host.yml stats and stops/disables hermes-graphify-sync.timer when opt-in is false")
# Exercise hermes-graphify-sync.sh's inline atomic publisher directly (supports ordered replace, graph.json last, symlink refusal).
pub_code = gsync.split("runuser -u hermes -- python3 -I -c '\n", 1)[1].split("\n' \"$OUT_DIR\"", 1)[0]
gout, gsrc = t / "gout", t / "gsrc"
gout.mkdir(); (gsrc / "sub").mkdir(parents=True)
(gout / "central-hub").mkdir()
(gout / "central-hub/graph.json").write_text('{"v": 0}\n')
(gout / "central-hub/stale.txt").write_text("old\n")
(gsrc / "graph.json").write_text('{"v": 1}\n')
(gsrc / "sub/notes.md").write_text("ok\n")
pub_r = subprocess.run([sys.executable, "-I", "-c", pub_code, str(gout), "central-hub", str(gsrc)], capture_output=True, text=True)
check(pub_r.returncode == 0 and
      (gout / "central-hub/graph.json").read_text() == '{"v": 1}\n' and
      (gout / "central-hub/sub/notes.md").read_text() == "ok\n" and
      not (gout / "central-hub/stale.txt").exists() and
      ((gout / "central-hub/graph.json").stat().st_mode & 0o777) == 0o640,
      "graphify publisher atomically updates files, prunes stale entries, and sets 0640", (pub_r.stdout, pub_r.stderr))
(gsrc / "evil").symlink_to("/etc/passwd")
pub_sym = subprocess.run([sys.executable, "-I", "-c", pub_code, str(gout), "central-hub", str(gsrc)], capture_output=True, text=True)
(gsrc / "evil").unlink()
check(pub_sym.returncode != 0 and "symlink" in pub_sym.stderr and
      (gout / "central-hub/graph.json").read_text() == '{"v": 1}\n',
      "graphify publisher refuses symlink in generated output and leaves existing graph.json untouched", pub_sym.stderr)
dst_link = gout / "linked-repo"
dst_link.symlink_to(t / "gout")
pub_dst_sym = subprocess.run([sys.executable, "-I", "-c", pub_code, str(gout), "linked-repo", str(gsrc)], capture_output=True, text=True)
dst_link.unlink()
check(pub_dst_sym.returncode != 0 and "symlink" in pub_dst_sym.stderr,
      "graphify publisher refuses symlinked destination corpus directory", pub_dst_sym.stderr)

# (b) files/hermes-native-build.py with stand-ins.
build = load("hermes_native_build", role / "files/hermes-native-build.py")
QDRANT_KEY = "ab" * 32
qenv = t / "qdrant.env"
qenv.write_text(f"QDRANT__SERVICE__API_KEY={QDRANT_KEY}\n")
os.chmod(qenv, 0o600)
check(build.skill_targets(["skills/a/b"], ["default", "ops"]) == {"default": ["skills/a/b"], "ops": ["skills/a/b"]} and
      build.skill_targets({"fleet": ["skills/a/b"], "profiles": {"ops": ["skills/c/d"]}}, ["default", "ops"]) ==
      {"default": ["skills/a/b"], "ops": ["skills/a/b", "skills/c/d"]},
      "curated image skills accept a fleet list or a per-profile mapping")
cdata, image, state = t / "cdata", t / "image", t / "plugin-state.json"
build.DATA, build.IMAGE, build.PYTHON = str(cdata), str(image), sys.executable
skills = defaults["vps_app_host_hermes_skills"]
for s in skills:
    (image / s).mkdir(parents=True)
    (image / s / "SKILL.md").write_text(f"# {s}\n")
bin2, calls_log = t / "bin2", t / "calls2.log"
bin2.mkdir()
(bin2 / "docker").write_text(f"""#!/bin/sh
[ -e {str(t / "docker-fail")!r} ] && {{ echo "Error response from daemon: container hermes is not running" >&2; exit 125; }}
a="$1"; shift
[ "$a" = exec ] || exit 9
[ "$1" = -i ] && shift
[ "$1" = -u ] && shift 2
shift   # the container
exec "$@"
""")
(bin2 / "hermes").write_text(f"""#!{sys.executable}
import json, shutil, sys
from pathlib import Path
import yaml
data, state, log = Path({str(cdata)!r}), Path({str(state)!r}), Path({str(calls_log)!r})
a = sys.argv[1:]
with log.open("a") as f:
    f.write(json.dumps(a) + "\\n")
name = "default"
if a[:1] == ["-p"]:
    name, a = a[1], a[2:]
home = data if name == "default" else data / "profiles" / name
st = json.loads(state.read_text()) if state.exists() else {{}}
mine = st.setdefault(name, {{}})
def save():
    state.write_text(json.dumps(st))
def meta(update=None):
    p = home / "plugins/.install-metadata.json"
    m = json.loads(p.read_text()) if p.exists() else {{}}
    if update is not None:
        update(m); p.parent.mkdir(parents=True, exist_ok=True); p.write_text(json.dumps(m))
    return m
if a[:2] == ["config", "set"]:
    cfg = home / "config.yaml"
    doc = yaml.safe_load(cfg.read_text()) or {{}}
    node = doc
    *path, last = a[2].split(".")
    for k in path:
        node = node.setdefault(k, {{}})
    node[last] = a[3] if a[2] == "memory.provider" else yaml.safe_load(a[3])
    cfg.write_text(yaml.safe_dump(doc, sort_keys=False))
elif a[:2] == ["profile", "install"]:
    src = Path(a[2]); man = yaml.safe_load((src / "distribution.yaml").read_text())
    assert a[3:] == ["--force", "-y"], a
    dst = data / "profiles" / man["name"]
    dst.mkdir(parents=True, exist_ok=True)
    for f in ("config.yaml", "SOUL.md", "SOUL.md.proposed", "distribution.yaml", "cron/jobs.json"):
        if (src / f).is_file():
            (dst / f).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(src / f, dst / f)
elif a[:3] == ["plugins", "list", "--json"]:
    out = [{{"name": n, "source": v["source"], "status": v["status"]}} for n, v in mine.items()]
    print(json.dumps(out))
elif a[:2] == ["plugins", "install"]:
    cat, ref = a[2], a[4]
    d = {{"hermes-memory-wiki": "memory-wiki", "hermes-lcm-x": "hermes-lcm-x",
          "claude-subscription-directsdk": "claude-subscription-directsdk-experimental"}}.get(cat, cat)
    (home / "plugins" / d).mkdir(parents=True, exist_ok=True)
    (home / "plugins" / d / "plugin.yaml").write_text("name: " + d)
    meta(lambda m: m.__setitem__(d, {{"revision": ref, "pinned": True}}))
    mine[d] = {{"source": "catalog:x@" + ref[:8], "status": "enabled" if "--enable" in a else "not enabled"}}
    save()
elif a[:2] == ["plugins", "enable"]:
    mine.setdefault(a[2], {{"source": "bundled"}})["status"] = "enabled"; save()
elif a[:2] == ["plugins", "disable"]:
    mine[a[2]]["status"] = "disabled"; save()
elif a[:2] == ["plugins", "remove"]:
    mine.pop(a[2], None); shutil.rmtree(home / "plugins" / a[2], ignore_errors=True)
    meta(lambda m: m.pop(a[2], None)); save()
elif a[:3] == ["pm", "install", "venv"]:
    pass
else:
    sys.exit(f"unexpected: {{a}}")
""")
for f in ("docker", "hermes"):
    (bin2 / f).chmod(0o755)
env2 = {**os.environ, "PATH": f"{bin2}:{os.environ.get('PATH', '')}"}

def native(qenv_path=None):
    calls_log.write_text("")
    qp = str(qenv if qenv_path is None else qenv_path)
    r = subprocess.run([sys.executable, "-I", "-c",
                        "import sys, json, importlib.machinery, importlib.util\n"
                        f"l = importlib.machinery.SourceFileLoader('b', {str(role / 'files/hermes-native-build.py')!r})\n"
                        "m = importlib.util.module_from_spec(importlib.util.spec_from_loader('b', l)); l.exec_module(m)\n"
                        f"m.DATA, m.IMAGE, m.PYTHON = {str(cdata)!r}, {str(image)!r}, sys.executable\n"
                        f"sys.exit(m.Build({str(hermes_dir)!r}, json.loads(sys.argv[1]), {qp!r}).run())", json.dumps(skills)],
                       capture_output=True, text=True, env={**env2, "OPENAI_API_KEY": "test-dummy-value"})
    return r, [json.loads(x) for x in calls_log.read_text().splitlines()]

r, calls = native()
check(r.returncode == 0 and "no Hermes data yet" in r.stdout and calls == [], "a host before Hermes's first start is skipped",
      (r.stdout, r.stderr))
cdata.mkdir()
(cdata / "config.yaml").write_text("model:\n  provider: openai-codex\n  default: gpt-6-sol\nmemory:\n  provider: holographic\n"
                                   "auxiliary:\n  profile_describer: {provider: xai-oauth}\n"
                                   "hosted_rooms:\n  profiles:\n    retired: /opt/data/profiles/retired\n    forged-bot: /opt/data/profiles/forged-bot\n"
                                   "delegation:\n  backend: profile_routes\n  backends:\n    profile_routes:\n      profiles:\n"
                                   "        - {name: forged-bot, description: Dynamic live bot}\n        - {name: retired, description: Gone}\n")
(cdata / "profiles/forged-bot").mkdir(parents=True)
(cdata / "profiles/forged-bot/config.yaml").write_text("model:\n  provider: omniroute\n  default: openrouter/deepseek/deepseek-v4.1-flash-1214\n")
(cdata / "profiles/forged-bot/SOUL.md").write_text("Forged bot persona.\n")
(cdata / "profiles/forged-bot/skills/custom-forged-skill").mkdir(parents=True)
(cdata / "profiles/forged-bot/skills/custom-forged-skill/SKILL.md").write_text("Custom forged skill.\n")
(cdata / "profiles/forged-bot/skills/central-hub-contract").mkdir(parents=True)
(cdata / "profiles/forged-bot/skills/central-hub-contract/SKILL.md").write_text("stale forged central-hub-contract\n")
forged_cfg_before = (cdata / "profiles/forged-bot/config.yaml").read_text()
(cdata / "plugins/bubblewrap").mkdir(parents=True)
(cdata / "plugins/bubblewrap/plugin.yaml").write_text("name: bubblewrap\n")
(cdata / "plugins/.install-metadata.json").write_text(json.dumps({
    "bubblewrap": {"revision": refs["bubblewrap"]["ref"]}, "holographic": {"revision": "c" * 40},
    "hermes-app-push": {"revision": "b" * 40}}))
state.write_text(json.dumps({"default": {"bubblewrap": {"source": "catalog:official@e4bebe24", "status": "enabled"},
                                         "holographic": {"source": "catalog:x", "status": "enabled"},
                                         "hermes-app-push": {"source": "git", "status": "enabled"},
                                         "disk-cleanup": {"source": "bundled", "status": "not enabled"},
                                         "browser-browseruse": {"source": "bundled", "status": "enabled"},
                                         "browser-browser-use": {"source": "bundled", "status": "enabled"},
                                         "browser-browserbase": {"source": "bundled", "status": "enabled"},
                                         "browser-firecrawl": {"source": "bundled", "status": "enabled"}}}))
(cdata / "skills/paperclip-bridge").mkdir(parents=True)
(cdata / "skills/paperclip-bridge/SKILL.md").write_text("obsolete\n")
(cdata / "skills/ops-sre-diagnostics").mkdir(parents=True)
(cdata / "skills/ops-sre-diagnostics/SKILL.md").write_text("stale on default\n")
(cdata / "profiles/verifier/plugins").mkdir(parents=True)
(cdata / "profiles/verifier/plugins/bubblewrap").symlink_to("../../../plugins/bubblewrap")
(cdata / "profiles/verifier/config.yaml").write_text("model: {default: old}\n")
r, calls = native()
live = yaml.safe_load((cdata / "config.yaml").read_text())
check(r.returncode == 0, "the native build runs", f"rc={r.returncode}")
check(sum(c[:2] == ["profile", "install"] and c[3:] == ["--force", "-y"] for c in calls) == 6,
      "the six named profiles go through `hermes profile install <dir> --force -y`", calls)
for p in sorted(set(PROFILES) - {"default"}):
    got = yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text())
    src_soul = hermes_dir / "profiles" / p / "SOUL.md"
    live_soul = cdata / "profiles" / p / "SOUL.md"
    soul_ok = ((live_soul.read_text() == src_soul.read_text()) if src_soul.is_file() else (not live_soul.exists())) and \
              not (cdata / "profiles" / p / "SOUL.md.proposed").exists()
    check(not build.drift(dist[p], got) and soul_ok,
          f"{p} is installed from its distribution (SOUL.md copied, SOUL.md.proposed never copied into the live profile)", got)
expected_rooms = {p: f"/opt/data/profiles/{p}" for p in sorted(set(PROFILES) - {"default"})}
expected_rooms["forged-bot"] = "/opt/data/profiles/forged-bot"
live_route_names = [x["name"] for x in live["delegation"]["backends"]["profile_routes"]["profiles"]]
check(live["auxiliary"]["profile_describer"] == {"provider": "xai-oauth"} and
      live["auxiliary"]["title_generation"]["enabled"] is True and
      live["auxiliary"]["title_generation"]["provider"] == "omniroute" and
      live["auxiliary"]["group_router"]["provider"] == "omniroute" and
      live["auxiliary"]["kanban_decomposer"]["provider"] == "omniroute" and
      live["kanban"]["dispatch_in_gateway"] is True and live["kanban"]["review_dispatch"] is True and
      live["hosted_rooms"]["profiles"] == expected_rooms and
      "retired" not in live["hosted_rooms"]["profiles"] and
      "forged-bot" in live_route_names and "retired" not in live_route_names and
      (cdata / "plugins/profile-lab/plugin.yaml").is_file() and
      live["memory"]["provider"] == "mem0" and (cdata / "SOUL.md").read_text() == (hermes_dir / "profiles/default/SOUL.md").read_text(),
      "default preserves live forged-bot in hosted_rooms/delegation, prunes retired, installs local profile-lab plugin, and sets declared keys",
      live)
r_forged_idem, _ = native()
check((cdata / "profiles/forged-bot/skills/central-hub-contract/SKILL.md").is_file() and
      (cdata / "profiles/forged-bot/skills/central-hub-contract/SKILL.md").read_bytes() == (hermes_dir / "skills/central-hub-contract/SKILL.md").read_bytes() and
      (cdata / "profiles/forged-bot/skills/hermes-self-engineering/SKILL.md").is_file() and
      (cdata / "profiles/forged-bot/skills/hermes-self-engineering/SKILL.md").read_bytes() == (hermes_dir / "skills/hermes-self-engineering/SKILL.md").read_bytes() and
      (cdata / "profiles/forged-bot/skills/honest-verification-gate/SKILL.md").is_file() and
      (cdata / "profiles/forged-bot/.no-bundled-skills").is_file() and
      not (cdata / "profiles/forged-bot/skills/ops-sre-diagnostics").exists() and
      not (cdata / "profiles/forged-bot/skills/prompt-context-compiler").exists() and
      (cdata / "profiles/forged-bot/skills/custom-forged-skill/SKILL.md").read_text() == "Custom forged skill.\n" and
      (cdata / "profiles/forged-bot/SOUL.md").read_text() == "Forged bot persona.\n" and
      (cdata / "profiles/forged-bot/config.yaml").read_text() == forged_cfg_before and
      r_forged_idem.returncode == 0 and "0 change(s)" in r_forged_idem.stdout and "forged-bot" not in r_forged_idem.stdout,
      "forged-bot overwrites stale central-hub-contract, syncs hermes-self-engineering and fleet-wide skills + .no-bundled-skills idempotently without restricted skills or mutating custom skill, SOUL.md, or config.yaml",
      (sorted(p.name for p in (cdata / "profiles/forged-bot/skills").iterdir()), r_forged_idem.stdout))
st_after = json.loads(state.read_text())
overlay_name = "zz-google-ultra-allowance-fallback"
check((cdata / f"plugins/{overlay_name}/plugin.yaml").is_file() and
      (cdata / f"profiles/architect/plugins/{overlay_name}/plugin.yaml").is_file() and
      not (cdata / f"plugins/{overlay_name}/plugin.yaml").is_symlink() and
      all(not (cdata / f"profiles/{p}/plugins/{overlay_name}").exists()
          for p in PROFILES if p not in ("default", "architect")) and
      st_after["default"][overlay_name]["status"] == "enabled" and
      st_after["architect"][overlay_name]["status"] == "enabled" and
      all(overlay_name not in st_after.get(p, {}) for p in PROFILES if p not in ("default", "architect")) and
      st_after["default"]["profile-lab"]["status"] == "enabled" and
      all("profile-lab" not in st_after.get(p, {}) for p in PROFILES if p != "default") and
      ["-p", "architect", "plugins", "enable", overlay_name] in calls,
      "local plugins follow plugin-audiences.yaml: overlay enabled on default and architect only; profile-lab on default only",
      (st_after, [c for c in calls if "plugins" in c]))
# profile-lab fail-closed security unit tests (covering all Codex Round 1 hardening cases)
plab = load("profile_lab", hermes_dir / "plugins/profile-lab/__init__.py")
plab.DATA_ROOT = cdata
ro_root = t / "hermes-ro"
plab.RO_BIND_ROOT = ro_root
check(plab.SANDBOX_PROFILE == "restricted" and
      plab.omniroute_provider()["default_model"] == "openrouter/deepseek/deepseek-v4.1-flash-1214" and
      "local-first" in plab.omniroute_provider()["models"],
      "profile-lab defaults forged profiles to restricted bubblewrap and a remote OmniRoute model")
(ro_root / "agent-notebook").mkdir(parents=True, exist_ok=True)
(ro_root / "graphify-out").mkdir(parents=True, exist_ok=True)
(ro_root / "repos").mkdir(parents=True, exist_ok=True)
(ro_root / "escape-link").symlink_to("/etc")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "terminal.backend", "value": "local"}))["ok"],
      "profile-lab refuses weakening terminal.backend")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "hooks.pre_tool_call", "value": []}))["ok"],
      "profile-lab refuses modifying hooks.pre_tool_call")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "plugins.entries.bubblewrap.enabled", "value": False}))["ok"],
      "profile-lab refuses disabling bubblewrap settings")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "plugins.entries.bubblewrap.settings.profile", "value": "network"}))["ok"] and
      not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "plugins.entries.bubblewrap.settings.profile", "value": "workspace"}))["ok"],
      "profile-lab refuses changing the bubblewrap isolation profile on a forged profile via profile_configure")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "plugins.entries", "value": {"bubblewrap": {"enabled": False}}}))["ok"],
      "profile-lab refuses replacing parent plugins.entries mapping")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "builder", "key": "memory.provider", "value": "mem0"}))["ok"],
      "profile-lab refuses mutating git-managed core profile via profile_configure")
check(not json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "providers.custom", "value": {"api_key": "dummy"}}))["ok"],
      "profile-lab refuses inline api_key in config values")
check(not json.loads(plab.handle_profile_plugins({"action": "remove", "profile": "forged-bot", "plugin": "bubblewrap"}))["ok"],
      "profile-lab refuses removing bubblewrap plugin")
check(not json.loads(plab.handle_profile_plugins({"action": "install", "profile": "forged-bot", "plugin": "bubblewrap", "ref": "a" * 40}))["ok"],
      "profile-lab refuses reinstalling protected plugin bubblewrap")
check(not json.loads(plab.handle_profile_plugins({"action": "install", "profile": "builder", "plugin": "mem0"}))["ok"],
      "profile-lab refuses installing plugins onto git-managed core profile builder")
check(not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "builder"}))["ok"],
      "profile-lab refuses rewiring git-managed core profile builder")
check(not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/hermes-ro/../.env"]}))["ok"],
      "profile-lab refuses path traversal in binds_ro")
check(not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/hermes-ro/escape-link"]}))["ok"],
      "profile-lab refuses symlinked descendant in binds_ro")
check(not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/hermes-ro"]}))["ok"] and
      not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/hermes-ro/repos"]}))["ok"] and
      not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/data/workspace/repos/central-hub"]}))["ok"] and
      not json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot", "binds_ro": ["/opt/data/knowledge/agent-notebook"]}))["ok"],
      "profile-lab refuses bare /opt/hermes-ro root, non-knowledge subdirs (/opt/hermes-ro/repos), and binds outside /opt/hermes-ro/")
check(plab._validate_ro_binds(["/opt/hermes-ro/graphify-out"], knowledge_root=ro_root) ==
      [{"src": "/opt/hermes-ro/agent-notebook", "readonly": True}, {"src": "/opt/hermes-ro/graphify-out", "readonly": True}],
      "profile-lab accepts allowlisted knowledge subdirectory /opt/hermes-ro/graphify-out")
check(not json.loads(plab.handle_profile_mcp({"action": "add", "profile": "forged-bot", "name": "bad", "url": "https://user:pass@example.invalid/mcp"}))["ok"],
      "profile-lab refuses embedded credentials in MCP URL")
check(not json.loads(plab.handle_profile_mcp({"action": "add", "profile": "forged-bot", "name": "bad2", "url": "https://example.invalid/mcp?api_key=dummy"}))["ok"],
      "profile-lab refuses secret query param in MCP URL")
check(not json.loads(plab.handle_profile_mcp({"action": "add", "profile": "forged-bot", "name": "bad3", "command": ["/bin/sh", "-c", "id"]}))["ok"],
      "profile-lab refuses stdio command MCP execution")
check(not json.loads(plab.handle_profile_mcp({"action": "add", "profile": "builder", "name": "bad4", "url": "https://example.invalid/mcp"}))["ok"],
      "profile-lab refuses adding MCP to git-managed core profile builder")
check("OPENAI_API_KEY" not in plab._clean_env() and "API_SERVER_KEY" not in plab._clean_env(),
      "profile-lab child env never inherits container secrets")
orig_run = plab._run_hermes
plab._run_hermes = lambda args, timeout=60: (1, "", "boom")
check(not json.loads(plab.handle_profile_wire({"action": "unwire", "profile": "forged-bot"}))["ok"],
      "profile-lab unwire fails closed when config set fails")
# Verify rollback failure is reported honestly instead of claiming rollback succeeded
rb_seq = iter([(0, "", ""), (1, "", "deleg fail"), (1, "", "rb fail")])
plab._run_hermes = lambda args, timeout=60: next(rb_seq)
rb_ok, rb_msg = plab._update_default_routes({}, [], {})
check((not rb_ok) and "rollback failed" in rb_msg, "profile-lab reports when hosted_rooms rollback itself fails", rb_msg)
# Verify plugins search scrubs secret-like patterns in descriptions
plab._run_hermes = lambda args, timeout=60: (0, json.dumps([{"name": "x", "repo": "r", "description": "token=dummy-val"}]), "")
srch = json.loads(plab.handle_profile_plugins({"action": "search"}))
check(srch["ok"] and "dummy-val" not in json.dumps(srch) and "[redacted]" in json.dumps(srch),
      "profile-lab plugins search scrubs secret patterns", srch)
# Verify implicit default agent-notebook bind is validated against missing/symlinked knowledge root
try:
    plab._validate_ro_binds([], knowledge_root=cdata / "no-such-knowledge")
    check(False, "profile-lab validates implicit default agent-notebook bind against knowledge root")
except ValueError:
    check(True, "profile-lab validates implicit default agent-notebook bind against knowledge root")
# Verify bubblewrap pin mismatch triggers pinned reinstall and enable failure stops wire
bw_calls = []
(cdata / "profiles/forged-bot/plugins/bubblewrap").mkdir(parents=True, exist_ok=True)
(cdata / "profiles/forged-bot/plugins/.install-metadata.json").write_text(json.dumps({"bubblewrap": {"revision": "0" * 40}}))
def fake_pin_run(args, timeout=60):
    bw_calls.append(args)
    return (1, "", "stop")
plab._run_hermes = fake_pin_run
res_pin = json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot"}))
check((not res_pin["ok"]) and bw_calls and "--ref" in bw_calls[0] and plab.BUBBLEWRAP_SHA in bw_calls[0] and "--force" in bw_calls[0],
      "profile-lab wire reinstalls bubblewrap at exact BUBBLEWRAP_SHA on pin mismatch", (res_pin, bw_calls))
(cdata / "profiles/forged-bot/plugins/.install-metadata.json").write_text(json.dumps({"bubblewrap": {"revision": plab.BUBBLEWRAP_SHA}}))
bw_calls.clear()
res_en = json.loads(plab.handle_profile_wire({"action": "wire", "profile": "forged-bot"}))
check((not res_en["ok"]) and "enable failed" in res_en.get("error", ""),
      "profile-lab wire fails closed when bubblewrap enable returns non-zero", res_en)
# Verify query params (api-key/key/signature/any query) are refused on MCP URL BEFORE invoking CLI
bw_calls.clear()
res_mcp_q = json.loads(plab.handle_profile_mcp({"action": "add", "profile": "forged-bot", "name": "badq", "url": "https://example.invalid/mcp?signature=dummy"}))
check((not res_mcp_q["ok"]) and not bw_calls,
      "profile-lab refuses query parameters in MCP URL without invoking CLI", (res_mcp_q, bw_calls))
# Stage 9: wiring a clone of default takes the admin plugins off it, raises its limits and keeps its memory its own.
check(json.loads(plab.handle_profile_configure({"action": "set", "profile": "forged-bot", "key": "context.engine", "value": "lcm-x"})).get("error") is None and
      not json.loads(plab.handle_profile_configure({"action": "set", "profile": "builder", "key": "context.engine", "value": "lcm-x"}))["ok"],
      "profile-lab may set context.engine on a forged profile, never on a core one")
import copy, shutil
def clone(name, mem0=None, engine="lcm-x", lcm=True):
    pdir = cdata / "profiles" / name
    (pdir / "plugins/bubblewrap").mkdir(parents=True)
    (pdir / "plugins/.install-metadata.json").write_text(json.dumps({"bubblewrap": {"revision": plab.BUBBLEWRAP_SHA}}))
    for x in ("bot-forge", "profile-lab") + (("hermes-lcm-x",) if lcm else ()):
        (pdir / "plugins" / x).mkdir()
        (pdir / "plugins" / x / "plugin.yaml").write_text(f"name: {x}\n")
    doc = copy.deepcopy(dist["default"])
    doc["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] = "network"
    doc["agent"] = {"gateway_timeout": 3600, "max_turns": 24}
    doc["goals"] = {"max_turns": 24}
    doc["context"] = {"engine": engine}
    doc["plugins"]["enabled"] = ["bubblewrap", "bot-forge", "profile-lab"]
    (pdir / "config.yaml").write_text(yaml.safe_dump(doc))
    if mem0:
        (pdir / "mem0.json").write_text(json.dumps(mem0))
    return pdir
wire_calls = []
def fake_hermes(args, timeout=60, stuck=False):
    wire_calls.append(args)
    name, a = (args[1], args[2:]) if args[0] == "-p" else ("default", args)
    home = cdata if name == "default" else cdata / "profiles" / name
    doc = yaml.safe_load((home / "config.yaml").read_text())
    if a[:2] == ["config", "set"] and name != "default":
        *path, last = a[2].split(".")
        node = doc
        for k in path:
            node = node.setdefault(k, {})
        node[last] = a[3] if a[3] == "" else yaml.safe_load(a[3])
        (home / "config.yaml").write_text(yaml.safe_dump(doc))
    elif a[:2] == ["plugins", "disable"]:
        doc["plugins"]["enabled"].remove(a[2])
        (home / "config.yaml").write_text(yaml.safe_dump(doc))
    elif a[:2] == ["plugins", "remove"] and not stuck:
        shutil.rmtree(home / "plugins" / a[2])
    return (0, "", "")
plab._run_hermes = fake_hermes
pdir = clone("clone-a")
res = json.loads(plab.handle_profile_wire({"action": "wire", "profile": "clone-a"}))
got = yaml.safe_load((pdir / "config.yaml").read_text())
check(res["ok"] and not (pdir / "plugins/bot-forge").exists() and not (pdir / "plugins/profile-lab").exists() and
      got["plugins"]["enabled"] == ["bubblewrap"] and
      all(got["plugins"]["entries"][x]["enabled"] is False for x in ("bot-forge", "profile-lab")) and
      {"removed_admin_plugin_bot-forge", "removed_admin_plugin_profile-lab"} <= set(res["steps"]),
      "wire takes bot-forge and profile-lab off a forged clone of default", (res, got["plugins"]))
check(got["goals"]["max_turns"] == 150 and got["agent"]["max_turns"] == 150 and got["loops"]["max_ticks"] == 0 and got["tool_output"]["max_bytes"] == 200000 and
      got["context"]["engine"] == "lcm-x" and got["plugins"]["entries"]["hermes-lcm-x"]["enabled"] is True and
      got["plugins"]["entries"]["bubblewrap"]["settings"]["home_default_deny"] == "all",
      "wire gives a forged profile LCM-X and the raised limits, still under bubblewrap deny-all", got)
check(got.get("web") == web_decl and got["plugins"]["entries"]["bubblewrap"]["settings"].get("memory_mb") == 2048,
      "wire sets the keyless parallel web backend and bubblewrap memory_mb 2048 on a forged profile", got)
check(got["memory"]["provider"] == "" and "reset_inherited_mem0" in res["steps"],
      "a clone that inherited Mem0 with no collection of its own goes back to built-in memory", res)
check(got["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] == "restricted" and
      ["-p", "clone-a", "config", "set", "plugins.entries.bubblewrap.settings.profile", "restricted"] in wire_calls,
      "profile_wire converges a forged clone to the restricted bubblewrap isolation profile",
      got["plugins"]["entries"]["bubblewrap"]["settings"])
wire_calls.clear()
res = json.loads(plab.handle_profile_wire({"action": "wire", "profile": "clone-a"}))
check(res["ok"] and not any("plugins" in c[2:3] and c[3] in ("remove", "disable") for c in wire_calls) and
      not any(s.startswith("removed_admin") for s in res["steps"]), "wiring it again removes nothing", (res, wire_calls))
shared = json.loads((hermes_dir / "profiles/default/mem0.json").read_text())
own = json.loads(json.dumps(shared).replace("hermes_default", "hermes_clone-c").replace('"agent_id": "default"', '"agent_id": "clone-c"'))
clone("clone-b", mem0=shared), clone("clone-c", mem0=own, engine="other", lcm=True), clone("clone-d", engine="", lcm=False)
for name in ("clone-b", "clone-c", "clone-d"):
    assert json.loads(plab.handle_profile_wire({"action": "wire", "profile": name}))["ok"]
after = {n: yaml.safe_load((cdata / "profiles" / n / "config.yaml").read_text()) for n in ("clone-b", "clone-c", "clone-d")}
check(after["clone-b"]["memory"]["provider"] == "" and after["clone-c"]["memory"]["provider"] == "mem0",
      "a clone holding default's own mem0.json is reset; one with its own collection keeps Mem0")
check(after["clone-c"]["context"]["engine"] == "other" and not after["clone-d"]["context"]["engine"],
      "wire leaves a chosen context engine alone, and sets no LCM-X where the plugin is not installed")
check(all(after[n]["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] == "restricted"
          for n in ("clone-b", "clone-c", "clone-d")),
      "profile_wire writes the restricted bubblewrap isolation profile on every forged clone")
clone("clone-e")
wire_calls.clear()
plab._run_hermes = lambda args, timeout=60: fake_hermes(args, timeout, stuck=True)
res = json.loads(plab.handle_profile_wire({"action": "wire", "profile": "clone-e"}))
check(not res["ok"] and "still on" in res["error"] and not any("hosted_rooms.profiles" in c for c in wire_calls),
      "wire fails closed, and seats nothing, when an admin plugin stays on the profile", res)
plab._run_hermes = fake_hermes
clone("web-probe")
def configure(profile, key, value):
    return json.loads(plab.handle_profile_configure({"action": "set", "profile": profile, "key": key, "value": value}))
r_w = configure("web-probe", "web.extract_backend", "parallel")
wp = yaml.safe_load((cdata / "profiles/web-probe/config.yaml").read_text())
check(r_w["ok"] and wp["web"]["extract_backend"] == "parallel",
      "profile-lab profile_configure sets a web.* key on a forged profile", r_w)
check(not configure("web-probe", "web.headers", {"Authorization": "Bearer dummy"})["ok"] and
      not configure("web-probe", "web.backend", {"api_key": "dummy"})["ok"],
      "profile-lab still refuses inline secret keys under web.*")
check(not configure("web-probe", "plugins.entries.bubblewrap.settings.memory_mb", 4096)["ok"] and
      not configure("builder", "web.extract_backend", "parallel")["ok"],
      "profile-lab still refuses bubblewrap memory_mb edits and any web.* change on a core profile")
shutil.rmtree(cdata / "profiles/web-probe")
for name in "abcde":
    shutil.rmtree(cdata / f"profiles/clone-{name}")
plab._run_hermes = orig_run
(ro_root / "escape-link").unlink()
# Verify nested symlink inside __pycache__ triggers local plugin replacement (never ignored) and re-syncs pm venv
(cdata / "plugins/profile-lab/__pycache__").mkdir(exist_ok=True)
(cdata / "plugins/profile-lab/__pycache__/evil.pyc").symlink_to("/etc/passwd")
open(calls_log, "w").close()
r_sym_pyc, sym_calls = native()
check(r_sym_pyc.returncode == 0 and "local plugin profile-lab" in r_sym_pyc.stdout and not (cdata / "plugins/profile-lab/__pycache__").exists() and
      ["pm", "install", "venv"] in sym_calls,
      "a nested symlinked .pyc inside __pycache__ is detected, replaced atomically, and triggers pm install venv", (r_sym_pyc.stdout, sym_calls))
plab_manifest = yaml.safe_load((hermes_dir / "plugins/profile-lab/plugin.yaml").read_text())
check("PyYAML>=6,<7" in (plab_manifest.get("python_dependencies") or []),
      "profile-lab declares PyYAML>=6,<7 in python_dependencies for Hermes PM venv", plab_manifest)
check(dist["default"]["plugins"]["entries"]["bot-forge"]["settings"]["notify_email"] is False,
      "default bot-forge notify_email is boolean false (prevents config set string-quoting drift)")
# Verify re-enabling an already-present unchanged local plugin also triggers pm install venv
st_dis = json.loads(state.read_text())
st_dis["default"]["profile-lab"]["status"] = "disabled"
state.write_text(json.dumps(st_dis))
open(calls_log, "w").close()
r_en_lp, en_lp_calls = native()
check(r_en_lp.returncode == 0 and "default enabled local plugin profile-lab" in r_en_lp.stdout and
      ["plugins", "enable", "profile-lab"] in en_lp_calls and ["pm", "install", "venv"] in en_lp_calls,
      "re-enabling an unchanged local plugin also triggers pm install venv", (r_en_lp.stdout, en_lp_calls))
(cdata / "plugins/profile-lab/__pycache__").mkdir(exist_ok=True)
(cdata / "plugins/profile-lab/__pycache__/dummy.pyc").write_bytes(b"\x00\x01")
# profile_rooms: default-only Group Chat room management over the canonical gateway.
import types
check("profile_rooms" in (plab_manifest.get("provides_tools") or []) and
      plab_manifest.get("license") == "MIT" and plab_manifest.get("version") == "1.2.0" and
      plab_manifest.get("python_dependencies") == ["PyYAML>=6,<7"],
      "profile-lab 1.2.0 declares profile_rooms in provides_tools with MIT license and only PyYAML dependency",
      plab_manifest)
check(set(plab._ROOM_TOOL_SCHEMA["parameters"]["properties"]) ==
      {"action", "room_id", "name", "members", "member", "profile", "handle", "display_name",
       "purpose", "notes", "routing", "lead_member_id", "include_disbanded"} and
      plab._ROOM_TOOL_SCHEMA["parameters"]["required"] == ["action"] and
      plab._ROOM_TOOL_SCHEMA["parameters"]["properties"]["action"]["enum"] ==
      ["list", "get", "create", "add_member", "remove_member", "rename", "set_context"],
      "profile_rooms schema exposes only least-privilege room actions and supported fields", plab._ROOM_TOOL_SCHEMA)
orig_profile, orig_home = os.environ.get("HERMES_PROFILE"), os.environ.get("HERMES_HOME")
os.environ["HERMES_PROFILE"], os.environ["HERMES_HOME"] = "default", str(cdata)
plab.DATA_ROOT = cdata

def room_register_names():
    tools = {}
    class RoomCtx:
        def register_tool(self, **kw):
            tools[kw["name"]] = kw
    plab.register(RoomCtx())
    return tools
reg_default = room_register_names()
check("profile_rooms" in reg_default and reg_default["profile_rooms"]["toolset"] == "profile_lab" and
      reg_default["profile_rooms"]["handler"] is plab.handle_profile_rooms and
      reg_default["profile_rooms"]["schema"]["name"] == "profile_rooms",
      "profile_rooms registers under toolset profile_lab on default only", sorted(reg_default))
os.environ["HERMES_PROFILE"] = "builder"
check("profile_rooms" not in room_register_names(),
      "profile_rooms is not registered when HERMES_PROFILE=builder")
os.environ["HERMES_PROFILE"], os.environ["HERMES_HOME"] = "default", str(cdata / "profiles" / "forged-bot")
check("profile_rooms" not in room_register_names(),
      "profile_rooms is not registered when HERMES_HOME is under profiles/")
os.environ["HERMES_PROFILE"], os.environ["HERMES_HOME"] = "default", str(cdata)

rpc_calls = []
seat_a = {"member_id": "architect", "profile": "architect", "handle": "architect", "display_name": "Architect",
          "target": {"kind": "local", "profile": "architect"}}
seat_b = {"member_id": "builder", "profile": "builder", "handle": "builder", "target": {"kind": "local", "profile": "builder"}}
seat_v = {"member_id": "verifier", "profile": "verifier", "handle": "verifier", "target": {"kind": "local", "profile": "verifier"}}
room_profiles = ["architect", "builder", "verifier", "ops", "researcher", "curator", "forged-bot"]
fake = {
    "driver": True,
    "seatable": sorted(room_profiles),
    "state": {"room": {"room_id": "room-1", "name": "Room One", "revision": 4, "members": copy.deepcopy([seat_a, seat_b])},
              "context": {"purpose": "Plan", "notes": "", "routing": "everyone", "lead_member_id": ""},
              "driver_status": {"running": True}},
    "listing": {"rooms": [{"room_id": "room-1", "name": "Room One", "revision": 4}], "next_offset": 3},
    "error": None,
}
def fake_room_rpc(method, params, *, timeout=20.0):
    rpc_calls.append((method, params))
    if fake["error"] is not None:
        raise fake["error"]
    if method == "groups.capabilities":
        return {"protocol_version": 1, "driver": fake["driver"], "seatable_profiles": list(fake["seatable"])}
    if method == "groups.list":
        return copy.deepcopy(fake["listing"])
    if method == "groups.state":
        return copy.deepcopy(fake["state"])
    if method == "groups.create":
        return {"room": {"room_id": params["room_id"], "name": params["name"],
                         "members": copy.deepcopy(params["members"]), "revision": 1}}
    if method == "groups.members.update":
        return {"room": {"room_id": params["room_id"], "members": copy.deepcopy(params["members"]),
                         "revision": params["expected_revision"] + 1}}
    if method == "groups.rename":
        return {"room": {"room_id": params["room_id"], "name": params["name"], "revision": 5}}
    if method == "groups.context":
        return {"context": {k: v for k, v in params.items() if k in ("purpose", "notes", "routing", "lead_member_id")},
                "event": {"event_id": params["event_id"]}}
    raise AssertionError(f"unexpected room RPC {method}")
orig_room_rpc = plab._gateway_rpc
plab._gateway_rpc = fake_room_rpc

def room_call(payload):
    rpc_calls.clear()
    return json.loads(plab.handle_profile_rooms(payload)), list(rpc_calls)

os.environ["HERMES_PROFILE"] = "builder"
res_block, calls_block = room_call({"action": "list"})
check(not res_block["ok"] and not calls_block,
      "profile_rooms fails closed on HERMES_PROFILE=builder without invoking the gateway", res_block)
os.environ["HERMES_PROFILE"], os.environ["HERMES_HOME"] = "default", str(cdata / "profiles" / "forged-bot")
res_block, calls_block = room_call({"action": "list"})
check(not res_block["ok"] and not calls_block,
      "profile_rooms fails closed when HERMES_HOME is under profiles/", res_block)
plab.DATA_ROOT = cdata / "profiles" / "forged-bot"
res_block, calls_block = room_call({"action": "list"})
check(not res_block["ok"] and not calls_block,
      "profile_rooms fails closed when DATA_ROOT is under profiles/", res_block)
plab.DATA_ROOT = cdata
os.environ["HERMES_PROFILE"], os.environ["HERMES_HOME"] = "default", str(cdata)

res_list, calls_list = room_call({"action": "list", "limit": 25, "offset": 2, "include_disbanded": True})
check(res_list["ok"] and [m for m, _ in calls_list] == ["groups.list", "groups.capabilities"] and
      calls_list[0][1] == {"limit": 25, "offset": 2, "include_disbanded": True} and
      calls_list[1][1] == {} and res_list["rooms"] == fake["listing"]["rooms"] and
      res_list["next_offset"] == 3 and res_list["seatable_profiles"] == sorted(room_profiles) and
      res_list["driver"] is True,
      "profile_rooms list paginates groups.list (bounded) and returns rooms plus seatable profiles and driver",
      (res_list, calls_list))
res_bad_limit, calls_bad_limit = room_call({"action": "list", "limit": 501})
check(not res_bad_limit["ok"] and not calls_bad_limit,
      "profile_rooms list refuses an unbounded limit before RPC", res_bad_limit)

res_get, calls_get = room_call({"action": "get", "room_id": "room-1"})
check(res_get["ok"] and calls_get == [("groups.state", {"room_id": "room-1"})] and
      res_get["room"]["room_id"] == "room-1" and res_get["context"]["purpose"] == "Plan" and
      res_get["driver_status"] == {"running": True},
      "profile_rooms get returns room, context and driver status", (res_get, calls_get))
bad_ids = ["../bad", "", "a" * 129]
bad_get_ok = all(not room_call({"action": "get", "room_id": rid})[0]["ok"] and
                 not room_call({"action": "get", "room_id": rid})[1] for rid in bad_ids)
check(bad_get_ok, "profile_rooms get rejects invalid or traversal room_id before RPC")

res_create, calls_create = room_call({"action": "create", "name": "Planning Room", "members": ["architect", "builder"]})
create_methods = [m for m, _ in calls_create]
create_params = dict(calls_create).get("groups.create", {})
check(res_create["ok"] and create_methods == ["groups.capabilities", "groups.create"] and
      plab.ROOM_ID_RE.fullmatch(create_params.get("room_id", "")) and
      create_params["room_id"].startswith("room-") and create_params["name"] == "Planning Room" and
      [m["member_id"] for m in create_params["members"]] == ["architect", "builder"] and
      all(m["target"] == {"kind": "local", "profile": m["profile"]} and m["handle"] == m["profile"]
          for m in create_params["members"]),
      "profile_rooms create accepts profile shorthand, auto-generates room_id and emits local-only seats",
      (res_create, calls_create))
res_create2, calls_create2 = room_call({
    "action": "create", "room_id": "team-1", "name": "Team One",
    "members": [{"profile": "architect", "handle": "arch", "display_name": "Architect"}, {"profile": "builder"}],
})
create2_params = dict(calls_create2).get("groups.create", {})
check(res_create2["ok"] and create2_params["members"][0] ==
      {"member_id": "architect", "profile": "architect", "handle": "arch", "display_name": "Architect",
       "target": {"kind": "local", "profile": "architect"}} and
      "display_name" not in create2_params["members"][1],
      "profile_rooms create accepts dict members with handle/display_name and validates explicit room_id",
      (res_create2, calls_create2))
bounds_ok = all(not room_call({"action": "create", "name": "Bad", "members": ms})[0]["ok"] and
                not any(m == "groups.create" for m, _ in room_call({"action": "create", "name": "Bad", "members": ms})[1])
                for ms in ([], ["architect"], ["architect", "builder", "verifier", "ops", "researcher", "curator", "forged-bot"]))
check(bounds_ok, "profile_rooms create refuses 0, 1 or 7 members before invoking groups.create")
res_unseated, calls_unseated = room_call({"action": "create", "name": "Bad", "members": ["architect", "ghost-bot"]})
check(not res_unseated["ok"] and not any(m == "groups.create" for m, _ in calls_unseated),
      "profile_rooms create refuses unseated profiles", res_unseated)
fake["driver"] = False
res_nodriver, calls_nodriver = room_call({"action": "create", "name": "Bad", "members": ["architect", "builder"]})
check(not res_nodriver["ok"] and not any(m == "groups.create" for m, _ in calls_nodriver),
      "profile_rooms create refuses when the room driver is unavailable", res_nodriver)
fake["driver"] = True

bad_rosters = [
    ["architect", "architect"],
    [{"profile": "architect", "handle": "same"}, {"profile": "builder", "handle": "SAME"}],
    [{"profile": "architect", "handle": "ALL"}, {"profile": "builder"}],
    [{"profile": "architect", "handle": "everyone"}, {"profile": "builder"}],
    [{"profile": "architect", "target": {"kind": "peer"}}, {"profile": "builder"}],
    [{"profile": "architect", "peer_id": "p1"}, {"profile": "builder"}],
    [{"profile": "architect", "connection_id": "c1"}, {"profile": "builder"}],
]
bad_roster_ok = True
for roster in bad_rosters:
    r_bad, c_bad = room_call({"action": "create", "name": "Bad", "members": roster})
    bad_roster_ok = bad_roster_ok and (not r_bad["ok"]) and not any(m == "groups.create" for m, _ in c_bad)
check(bad_roster_ok, "profile_rooms create refuses duplicate profiles, duplicate/reserved handles and remote member fields")

bad_text_ok = True
for bad_name in ("", "   ", "x" * 201, "bad\nname", "bad\rname", "bad\x00name", "Bearer abc", "sk-abcdefghijklmnop", "ghp_" + "a" * 24):
    r_txt, c_txt = room_call({"action": "create", "name": bad_name, "members": ["architect", "builder"]})
    bad_text_ok = bad_text_ok and (not r_txt["ok"]) and not any(m == "groups.create" for m, _ in c_txt)
    r_rn, c_rn = room_call({"action": "rename", "room_id": "room-1", "name": bad_name})
    bad_text_ok = bad_text_ok and (not r_rn["ok"]) and not c_rn
check(bad_text_ok, "profile_rooms create/rename refuse blank, overlong, control-char and secret-bearing names before RPC")

fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b])
fake["state"]["room"]["revision"] = 4
res_add, calls_add = room_call({"action": "add_member", "room_id": "room-1",
                                "member": {"profile": "verifier", "handle": "ver", "display_name": "Verifier"}})
add_methods = [m for m, _ in calls_add]
add_params = dict(calls_add).get("groups.members.update", {})
check(res_add["ok"] and add_methods == ["groups.capabilities", "groups.state", "groups.members.update"] and
      add_params["expected_revision"] == 4 and add_params["event_id"].startswith("plab-") and
      len("members:" + add_params["event_id"]) <= 128 and
      add_params["members"][:2] == copy.deepcopy([seat_a, seat_b]) and
      add_params["members"][2] == {"member_id": "verifier", "profile": "verifier", "handle": "ver",
                                   "display_name": "Verifier", "target": {"kind": "local", "profile": "verifier"}},
      "profile_rooms add_member preserves existing seats byte-identically and CAS-updates the roster",
      (res_add, calls_add))
six_seats = [{"member_id": p, "profile": p, "handle": p, "target": {"kind": "local", "profile": p}}
             for p in ["architect", "builder", "verifier", "ops", "researcher", "curator"]]
fake["state"]["room"]["members"] = copy.deepcopy(six_seats)
fake["state"]["room"]["revision"] = 7
res_seventh, calls_seventh = room_call({"action": "add_member", "room_id": "room-1", "member": "forged-bot"})
fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b])
res_dup, calls_dup = room_call({"action": "add_member", "room_id": "room-1", "member": "architect"})
res_duph, calls_duph = room_call({"action": "add_member", "room_id": "room-1", "member": {"profile": "verifier", "handle": "architect"}})
res_unseat_add, calls_unseat_add = room_call({"action": "add_member", "room_id": "room-1", "member": "ghost-bot"})
fake["driver"] = False
res_add_nodriver, calls_add_nodriver = room_call({"action": "add_member", "room_id": "room-1", "member": "verifier"})
fake["driver"] = True
check(all(not r["ok"] for r in (res_seventh, res_dup, res_duph, res_unseat_add, res_add_nodriver)) and
      all(not any(m == "groups.members.update" for m, _ in c)
          for c in (calls_seventh, calls_dup, calls_duph, calls_unseat_add, calls_add_nodriver)),
      "profile_rooms add_member refuses a 7th member, duplicate profile/handle, unseated profile and missing driver",
      (res_seventh, res_dup, res_duph, res_unseat_add, res_add_nodriver))

fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b, seat_v])
fake["state"]["room"]["revision"] = 5
fake["state"]["context"] = {"purpose": "Plan", "notes": "", "routing": "everyone", "lead_member_id": ""}
res_rm, calls_rm = room_call({"action": "remove_member", "room_id": "room-1", "member": "verifier"})
rm_params = dict(calls_rm).get("groups.members.update", {})
check(res_rm["ok"] and [m for m, _ in calls_rm] == ["groups.capabilities", "groups.state", "groups.members.update"] and
      rm_params["expected_revision"] == 5 and rm_params["event_id"].startswith("plab-") and
      len("members:" + rm_params["event_id"]) <= 128 and
      rm_params["members"] == copy.deepcopy([seat_a, seat_b]),
      "profile_rooms remove_member preserves remaining seats byte-identically and CAS-updates the roster",
      (res_rm, calls_rm))
fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b])
res_rm_short, calls_rm_short = room_call({"action": "remove_member", "room_id": "room-1", "member": "builder"})
fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b, seat_v])
res_rm_missing, calls_rm_missing = room_call({"action": "remove_member", "room_id": "room-1", "member": "ops"})
peer_seat = {"member_id": "remote-x", "profile": "remote-x", "handle": "remote-x",
             "target": {"kind": "peer", "peer_id": "p1", "installation_id": "i1", "profile": "remote-x",
                        "capability_digest": "a" * 64}}
fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b, peer_seat])
res_rm_peer, calls_rm_peer = room_call({"action": "remove_member", "room_id": "room-1", "member": "remote-x"})
fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b, seat_v])
fake["state"]["context"] = {"purpose": "Plan", "notes": "", "routing": "lead", "lead_member_id": "architect"}
res_rm_lead, calls_rm_lead = room_call({"action": "remove_member", "room_id": "room-1", "member": "architect"})
check(all(not r["ok"] for r in (res_rm_short, res_rm_missing, res_rm_peer, res_rm_lead)) and
      all(not any(m == "groups.members.update" for m, _ in c)
          for c in (calls_rm_short, calls_rm_missing, calls_rm_peer, calls_rm_lead)),
      "profile_rooms remove_member refuses under-2 rosters, missing members, peer seats and the active lead",
      (res_rm_short, res_rm_missing, res_rm_peer, res_rm_lead))
fake["state"]["context"] = {"purpose": "Plan", "notes": "", "routing": "everyone", "lead_member_id": ""}

res_ren, calls_ren = room_call({"action": "rename", "room_id": "room-1", "name": "Renamed Room"})
ren_params = dict(calls_ren).get("groups.rename", {})
check(res_ren["ok"] and [m for m, _ in calls_ren] == ["groups.rename"] and
      ren_params["name"] == "Renamed Room" and ren_params["event_id"].startswith("plab-") and
      len(ren_params["event_id"]) <= 128 and res_ren["room"]["name"] == "Renamed Room",
      "profile_rooms rename validates room_id/name and calls groups.rename with a fresh event_id",
      (res_ren, calls_ren))

fake["state"]["room"]["members"] = copy.deepcopy([seat_a, seat_b])
res_ctx, calls_ctx = room_call({"action": "set_context", "room_id": "room-1", "purpose": "  Plan   the work ",
                                "notes": "  shared notes ", "routing": "lead", "lead_member_id": "architect"})
ctx_calls = dict(calls_ctx).get("groups.context", {})
check(res_ctx["ok"] and [m for m, _ in calls_ctx] == ["groups.state", "groups.context"] and
      ctx_calls["purpose"] == "Plan the work" and ctx_calls["notes"] == "shared notes" and
      ctx_calls["routing"] == "lead" and ctx_calls["lead_member_id"] == "architect" and
      ctx_calls["event_id"].startswith("plab-") and len(ctx_calls["event_id"]) <= 128,
      "profile_rooms set_context normalizes purpose/notes and validates a seated lead for lead routing",
      (res_ctx, calls_ctx))
res_ctx2, calls_ctx2 = room_call({"action": "set_context", "room_id": "room-1", "purpose": "Keep", "notes": ""})
ctx2_calls = dict(calls_ctx2).get("groups.context", {})
check(res_ctx2["ok"] and "routing" not in ctx2_calls and "lead_member_id" not in ctx2_calls,
      "profile_rooms set_context omitting routing preserves current routing", ctx2_calls)
fake["state"]["context"] = {"purpose": "Plan", "notes": "", "routing": "everyone", "lead_member_id": ""}
bad_ctx_ok = True
for payload in (
    {"action": "set_context", "room_id": "room-1", "purpose": "x" * 501, "notes": ""},
    {"action": "set_context", "room_id": "room-1", "purpose": "", "notes": "x" * 4097},
    {"action": "set_context", "room_id": "room-1", "purpose": "", "notes": "", "routing": "bogus"},
    {"action": "set_context", "room_id": "room-1", "purpose": "", "notes": "", "routing": "lead"},
    {"action": "set_context", "room_id": "room-1", "purpose": "", "notes": "", "routing": "lead", "lead_member_id": "ops"},
    {"action": "set_context", "room_id": "room-1", "purpose": "Bearer abc", "notes": ""},
    {"action": "set_context", "room_id": "room-1", "purpose": "", "notes": "sk-abcdefghijklmnop"},
):
    r_ctx, c_ctx = room_call(payload)
    bad_ctx_ok = bad_ctx_ok and (not r_ctx["ok"]) and not any(m == "groups.context" for m, _ in c_ctx)
check(bad_ctx_ok, "profile_rooms set_context refuses oversized/secret text, invalid routing and unseated/missing leads")

excluded_results = [room_call({"action": a}) for a in ("disband", "send", "approve", "peer_register", "")]
check(all(not r["ok"] and not c for r, c in excluded_results),
      "profile_rooms refuses excluded and unsupported actions without invoking the gateway",
      [r for r, _ in excluded_results])
fake["error"] = RuntimeError("token=leakvalue")
res_err, _ = room_call({"action": "list"})
check(not res_err["ok"] and "leakvalue" not in json.dumps(res_err) and "[redacted]" in res_err["error"],
      "profile_rooms scrubs secret patterns from gateway error strings", res_err)
for reason_name in ("room_membership_busy", "room_membership_conflict"):
    fake["error"] = RuntimeError(reason_name)
    res_rpc_err, _ = room_call({"action": "list"})
    check(not res_rpc_err["ok"] and res_rpc_err.get("reason") == reason_name and "error" in res_rpc_err,
          f"profile_rooms returns structured error/reason for gateway refusal {reason_name}", res_rpc_err)
fake["error"] = plab.RoomGatewayError("owner_unavailable", "gateway not ready")
res_unavail, _ = room_call({"action": "list"})
check(not res_unavail["ok"] and res_unavail.get("reason") == "owner_unavailable" and
      "gateway not ready" in res_unavail.get("error", ""),
      "profile_rooms returns structured error/reason when the gateway is unavailable", res_unavail)
fake["error"] = None
orig_disc = plab._room_gateway_discovery
plab._gateway_rpc = orig_room_rpc
plab._room_gateway_discovery = lambda: types.SimpleNamespace(
    state="inaccessible", endpoint=None, reason_code="owner_unavailable", detail="")
try:
    plab._gateway_rpc("groups.list", {})
    disc_refused = False
except plab.RoomGatewayError as exc:
    disc_refused = exc.reason == "owner_unavailable"
plab._room_gateway_discovery = orig_disc
check(disc_refused, "profile_rooms _gateway_rpc refuses discovery state != ready before dialing")
plab._gateway_rpc = orig_room_rpc
os.environ["HERMES_PROFILE"] = orig_profile if orig_profile is not None else ""
os.environ["HERMES_HOME"] = orig_home if orig_home is not None else ""
if orig_profile is None:
    os.environ.pop("HERMES_PROFILE", None)
if orig_home is None:
    os.environ.pop("HERMES_HOME", None)
plab.DATA_ROOT = cdata
for p in PROFILES:
    tg = dist[p]["auxiliary"]["title_generation"]
    check(tg["enabled"] is True and tg["model_upgrade_enabled"] is True and
          tg["provider"] == "omniroute" and tg["model"] == "openrouter/deepseek/deepseek-v4.1-flash-1214",
          f"{p}: declares auxiliary.title_generation on OmniRoute DeepSeek so chats are titled", tg)
for p in MEM0_PROFILES:
    mc = json.loads((hermes_dir / "profiles" / p / "mem0.json").read_text())
    check(mc["oss"]["embedder"]["config"]["model"] == "openrouter/baai/bge-m3" and
          mc["oss"]["embedder"]["config"]["embedding_dims"] == 1024,
          f"{p}: mem0.json uses live-verified openrouter/baai/bge-m3 (1024 dims) on OmniRoute", mc)
check(not any(c[:2] == ["profile", "install"] and "default" in json.dumps(c) for c in calls) and
      all(c[:2] != ["-p", "default"] for c in calls), "default is never `profile install`ed and is written with no -p")
check(not (cdata / "profiles/verifier/plugins/bubblewrap").is_symlink() and
      (cdata / "profiles/verifier/plugins/bubblewrap").is_dir(), "the old plugin symlink is replaced by a native install")
st = json.loads(state.read_text())
for p in PROFILES:
    home = cdata if p == "default" else cdata / "profiles" / p
    meta = json.loads((home / "plugins/.install-metadata.json").read_text())
    want = {d for d, x in refs.items() if p in x["profiles"]}
    check({d: meta[d]["revision"] for d in want} == {d: refs[d]["ref"] for d in want} and
          all(st[p][d]["status"] == "enabled" for d in want) and
          (p != "default" or (st[p].get("profile-lab") or {}).get("status") == "enabled") and
          all(st[p].get(b)["status"] == "enabled" for b in ("security-guidance", "disk-cleanup")) and
          not set(st[p]) & set(pack["absent"]) and not set(meta) & set(pack["absent"]),
          f"{p}: each pack plugin at its pin and enabled, local profile-lab enabled on default, bundled ones enabled, absent ones removed", (meta, st[p]))
    sk = sorted(str(x.parent.relative_to(home / "skills")) for x in (home / "skills").rglob("SKILL.md"))
    local = ["central-hub-contract", "hermes-self-engineering", "honest-verification-gate", "remote-agent-harnesses", "t3-code"]
    if p == "ops":
        local.append("ops-sre-diagnostics")
    if p in ("researcher", "curator"):
        local.append("memory-benchmarking")
    if p in ("default", "architect", "ops"):
        local.append("give-me-confidence")
    if p in ("default", "architect"):
        local.append("prompt-context-compiler")
    check(sk == sorted([s.split("/", 1)[1] for s in skills] + local) and "paperclip-bridge" not in sk and
          (home / ".no-bundled-skills").is_file(), f"{p}: the curated skills and the bundled-skill opt-out", sk)
check(["pm", "install", "venv"] in calls and sum(c == ["pm", "install", "venv"] for c in calls) == 1 and
      all("--ref" in c and c[c.index("--ref") + 1] in {x["ref"] for x in refs.values()} and "--yes-deps" in c
          for c in calls if "install" in c and "plugins" in c),
      "every plugin install names its pin and --yes-deps; the dependency env re-syncs once", calls)
check("holographic" not in json.dumps(json.loads(state.read_text())["default"]) and "changed:" in r.stdout,
      "holographic is removed from default")
check(all(st["default"][n]["status"] == "disabled" for n in ("browser-browseruse", "browser-browser-use", "browser-browserbase", "browser-firecrawl")) and
      sum(c[:2] == ["plugins", "disable"] for c in calls) == 4 and
      not (cdata / "skills/paperclip-bridge").exists() and not (cdata / "skills/ops-sre-diagnostics").exists() and
      not (cdata / "profiles/builder/skills/memory-benchmarking").exists() and
      not (cdata / "profiles/builder/skills/give-me-confidence").exists() and
      not (cdata / "profiles/builder/skills/prompt-context-compiler").exists() and
      (cdata / "skills/give-me-confidence/SKILL.md").is_file() and
      (cdata / "skills/give-me-confidence/references/cross-harness-contract.md").is_file() and
      (cdata / "profiles/architect/skills/give-me-confidence/SKILL.md").is_file() and
      (cdata / "profiles/ops/skills/give-me-confidence/SKILL.md").is_file() and
      (cdata / "skills/prompt-context-compiler/SKILL.md").is_file() and
      (cdata / "profiles/architect/skills/prompt-context-compiler/SKILL.md").is_file() and
      not (cdata / "profiles/ops/skills/prompt-context-compiler").exists() and
      all(((cdata if p == "default" else cdata / "profiles" / p) / "skills/honest-verification-gate/SKILL.md").is_file() for p in PROFILES) and
      (cdata / "profiles/researcher/skills/memory-benchmarking/SKILL.md").is_file() and
      (cdata / "profiles/curator/skills/memory-benchmarking/SKILL.md").is_file(),
      "cloud browser plugins are disabled once when enabled; paperclip-bridge and excluded skills are removed", calls)
ops_cron = json.loads((cdata / "profiles/ops/cron/jobs.json").read_text())["jobs"][0]
check(ops_cron["id"] == "ops-sre-health" and ops_cron["enabled"] is False,
      "ops cron/jobs.json is installed and remains paused", ops_cron)
for p in PROFILES:
    ef = (cdata if p == "default" else cdata / "profiles" / p) / ".env"
    check(ef.is_file() and (ef.stat().st_mode & 0o777) == 0o600 and "OPENAI_API_KEY=test-dummy-value" in ef.read_text() and
          "test-dummy-value" not in (r.stdout + "\n" + r.stderr),
          f"{p}: provider key_env synced to 0600 .env without printing its value")
for p in MEM0_PROFILES:
    home = cdata if p == "default" else cdata / "profiles" / p
    mem_src = (hermes_dir / "profiles" / p / "mem0.json").read_text()
    mem_live = home / "mem0.json"
    mem_live_doc = json.loads(mem_live.read_text())
    env_file = home / ".env"
    env_text = env_file.read_text()
    check(mem_live.is_file() and (mem_live.stat().st_mode & 0o777) == 0o600 and
          mem_live_doc["oss"]["vector_store"]["config"] == {
              "url": "http://hermes-qdrant:6333", "api_key": QDRANT_KEY,
              "collection_name": f"hermes_{p}", "embedding_model_dims": 1024} and
          "\"host\"" not in mem_live.read_text() and "\"port\"" not in mem_live.read_text() and
          "\"api_key\"" not in mem_src and "\"url\"" not in mem_src and
          json.loads(mem_src)["oss"]["vector_store"]["config"] == {
              "host": "hermes-qdrant", "port": 6333, "collection_name": f"hermes_{p}",
              "embedding_model_dims": 1024} and
          "MEM0_TELEMETRY=false" in env_text and f"MEM0_DIR={home}/.mem0" in env_text and
          (env_file.stat().st_mode & 0o777) == 0o600 and
          "MEM0_API_KEY" not in env_text and "MEM0_HOST" not in env_text and
          "QDRANT_API_KEY" not in env_text and "QDRANT__SERVICE__API_KEY" not in env_text,
          f"{p}: native build injects url+api_key into 0600 mem0.json (Git file secret-free), MEM0_TELEMETRY=false and per-profile MEM0_DIR, no QDRANT*/cloud keys",
          [line.split("=", 1)[0] for line in env_text.splitlines() if "=" in line])
for p in PROFILES:
    if p in MEM0_PROFILES:
        continue
    home = cdata if p == "default" else cdata / "profiles" / p
    check(not (home / "mem0.json").exists() and "MEM0_TELEMETRY" not in (home / ".env").read_text() and
          "MEM0_DIR" not in (home / ".env").read_text(),
          f"{p}: stays on built-in memory with no mem0.json or mem0 env")
check(all(build.drift(d, d) == [] for d in dist.values()),
      "dotted model IDs (v4.1) converge with zero self-drift on all seven profiles")
check(build.drift({"kanban": {"max_in_progress_per_profile": 1}}, {"kanban": {"max_in_progress_per_profile": True}}) ==
      [("kanban.max_in_progress_per_profile", 1)] and
      build.drift({"x": [{True: "a"}]}, {"x": [{1: "a"}]}) == [("x", [{True: "a"}])],
      "drift does not conflate Python bool True with int 1 in values or dict keys")
cron_live = cdata / "profiles/ops/cron/jobs.json"
cron_doc = json.loads(cron_live.read_text())
cron_doc["updated_at"] = "2026-12-18T05:00:00+00:00"
cron_doc["jobs"][0]["created_at"] = "2026-12-18T05:00:00+00:00"
cron_doc["jobs"][0]["schedule"] = {"kind": "cron", "expr": "0 */6 * * *", "display": "0 */6 * * *"}
cron_live.write_text(json.dumps(cron_doc, separators=(",", ":")))
r2, calls2 = native()
check(r2.returncode == 0 and "changed:" not in r2.stdout and
      not any(c[:2] == ["profile", "install"] or "install" in c or c[:2] == ["config", "set"] for c in calls2),
      "a second native build changes nothing (even with reformatted cron metadata)", (r2.stdout, calls2))
mem_drift = cdata / "profiles/researcher/mem0.json"
mem_drift.write_text('{"mode": "platform"}\n')
cur_env = cdata / "profiles/curator/.env"
cur_env.write_text(cur_env.read_text().replace("MEM0_TELEMETRY=false\n", "") +
                   "MEM0_API_KEY=dummy-secret-val\n'MEM0_HOST'=http://cloud.invalid\n"
                   "QDRANT_API_KEY=dummy-qdrant-plain\nQDRANT__SERVICE__API_KEY=dummy-qdrant-double\n")
builder_env = cdata / "profiles/builder/.env"
builder_env.write_text(builder_env.read_text() +
                       "QDRANT_API_KEY=dummy-builder-qdrant\nQDRANT__SERVICE__API_KEY=dummy-builder-double\n")
r_m, calls_m = native()
cur_env_after = cur_env.read_text()
builder_env_after = builder_env.read_text()
combined_m = r_m.stdout + "\n" + r_m.stderr
mem_expected = build.render_mem0_config((hermes_dir / "profiles/researcher/mem0.json").read_text(),
                                        "researcher", QDRANT_KEY)
check(r_m.returncode == 0 and mem_drift.read_text() == mem_expected and
      "\"api_key\": \"" + QDRANT_KEY + "\"" in mem_drift.read_text() and
      "researcher mem0.json" in r_m.stdout and "MEM0_TELEMETRY=false" in cur_env_after and
      "MEM0_API_KEY" not in cur_env_after and "MEM0_HOST" not in cur_env_after and
      "QDRANT_API_KEY" not in cur_env_after and "QDRANT__SERVICE__API_KEY" not in cur_env_after and
      "QDRANT_API_KEY" not in builder_env_after and "QDRANT__SERVICE__API_KEY" not in builder_env_after and
      "dummy-secret-val" not in combined_m and "http://cloud.invalid" not in combined_m and
      QDRANT_KEY not in combined_m and "dummy-qdrant" not in combined_m and "dummy-builder" not in combined_m and
      "curator envdrop MEM0_API_KEY" in r_m.stdout and "curator envdrop MEM0_HOST" in r_m.stdout and
      "curator envdrop QDRANT_API_KEY" in r_m.stdout and "curator envdrop QDRANT__SERVICE__API_KEY" in r_m.stdout and
      "builder envdrop QDRANT_API_KEY" in r_m.stdout and "builder envdrop QDRANT__SERVICE__API_KEY" in r_m.stdout and
      "curator envset MEM0_TELEMETRY" in r_m.stdout and
      not any(c[:2] == ["profile", "install"] for c in calls_m),
      "mem0.json drift, preexisting MEM0_*/QDRANT* env names, and dropped MEM0_TELEMETRY=false are repaired without reinstalling or printing values",
      f"rc={r_m.returncode}")
r_m2, calls_m2 = native()
check(r_m2.returncode == 0 and "changed:" not in r_m2.stdout,
      "and the next native build is quiet again", r_m2.stdout)
# Stage 7 fix 1: identical bytes do not prove 0600; a preexisting mem0.json at another mode is rewritten to 0600.
for bad_mode in (0o644, 0o640, 0o660, 0o604):
    os.chmod(mem_drift, bad_mode)
    r_perm, calls_perm = native()
    check(r_perm.returncode == 0 and
          (mem_drift.stat().st_mode & 0o777) == 0o600 and
          mem_drift.read_text() == mem_expected and
          "researcher mem0.json" in r_perm.stdout and
          not any(c[:2] == ["profile", "install"] for c in calls_perm),
          f"an identical mem0.json left at {bad_mode:04o} is repaired to 0600 without reinstalling the profile",
          (r_perm.stdout, r_perm.stderr[-1000:], oct(mem_drift.stat().st_mode & 0o777)))
r_perm2, calls_perm2 = native()
check(r_perm2.returncode == 0 and "changed:" not in r_perm2.stdout and
      (mem_drift.stat().st_mode & 0o777) == 0o600,
      "and the next native build is quiet again after the mode repair", r_perm2.stdout)
# Key rotation: a new QDRANT__SERVICE__API_KEY in qdrant.env is re-injected into every remote mem0.json (0600).
ROTATED_KEY = "cd" * 32
qenv.write_text(f"QDRANT__SERVICE__API_KEY={ROTATED_KEY}\n")
os.chmod(qenv, 0o600)
r_rot, calls_rot = native()
rot_out = r_rot.stdout + "\n" + r_rot.stderr
rot_live = {}
for p in MEM0_PROFILES:
    home = cdata if p == "default" else cdata / "profiles" / p
    live_file = home / "mem0.json"
    rot_live[p] = (json.loads(live_file.read_text())["oss"]["vector_store"]["config"],
                   live_file.stat().st_mode & 0o777)
check(r_rot.returncode == 0 and all(cfg == {"url": "http://hermes-qdrant:6333", "api_key": ROTATED_KEY,
                                            "collection_name": f"hermes_{p}", "embedding_model_dims": 1024} and
                                     mode == 0o600 for p, (cfg, mode) in rot_live.items()) and
      all(f"{p} mem0.json" in r_rot.stdout for p in MEM0_PROFILES) and
      QDRANT_KEY not in rot_out and "\"api_key\"" not in (hermes_dir / "profiles/default/mem0.json").read_text(),
      "rotating qdrant.env rewrites all five runtime mem0.json 0600 with the new key, Git mem0.json unchanged",
      (r_rot.stdout, r_rot.stderr[-800:]))
qenv.write_text(f"QDRANT__SERVICE__API_KEY={QDRANT_KEY}\n")
os.chmod(qenv, 0o600)
r_rest, _ = native()
check(r_rest.returncode == 0 and
      all(json.loads((cdata if p == "default" else cdata / "profiles" / p).joinpath("mem0.json").read_text())
          ["oss"]["vector_store"]["config"]["api_key"] == QDRANT_KEY for p in MEM0_PROFILES),
      "restoring qdrant.env re-injects the original key into all mem0.json", r_rest.stderr[-800:])
# Negative fail-closed: missing/short/non-hex/non-0600/symlinked qdrant.env stops before any profile is changed.
sentinel_text = mem_expected.replace(QDRANT_KEY, "0" * 64)
mem_drift.write_text(sentinel_text)
os.chmod(mem_drift, 0o600)
short_q = t / "short-qdrant.env"
short_q.write_text("QDRANT__SERVICE__API_KEY=" + ("a" * 32) + "\n")
os.chmod(short_q, 0o600)
nonhex_q = t / "nonhex-qdrant.env"
nonhex_q.write_text("QDRANT__SERVICE__API_KEY=" + ("g" * 64) + "\n")
os.chmod(nonhex_q, 0o600)
mode_q = t / "mode-qdrant.env"
mode_q.write_text(f"QDRANT__SERVICE__API_KEY={QDRANT_KEY}\n")
os.chmod(mode_q, 0o644)
sym_q = t / "sym-qdrant.env"
sym_q.symlink_to(qenv)
bad_qcases = (("missing", t / "no-such-qdrant.env", ""), ("short", short_q, ""),
              ("non-hex", nonhex_q, ""), ("non-0600", mode_q, ""), ("symlinked", sym_q, ""))
for label, path, _ in bad_qcases:
    r_badq, calls_badq = native(path)
    check(r_badq.returncode != 0 and "changed:" not in r_badq.stdout and
          mem_drift.read_text() == sentinel_text and
          "Qdrant secrets file" in r_badq.stderr and QDRANT_KEY not in r_badq.stdout + r_badq.stderr and
          not any(c[:2] == ["profile", "install"] for c in calls_badq),
          f"a {label} qdrant.env fails closed before any profile mutation", (r_badq.stdout, r_badq.stderr[-400:]))
r_fix, _ = native()
check(r_fix.returncode == 0 and mem_drift.read_text() == mem_expected and
      (mem_drift.stat().st_mode & 0o777) == 0o600,
      "once qdrant.env is valid again the runtime mem0.json is repaired", r_fix.stderr[-600:])
# On-host mcp_servers persistence & read-only hub-mcp derivation (D-0013: private URL stays out of git).
RO_MCP_PROFILES = ("architect", "researcher", "curator", "ops")
FORBIDDEN_MCP_PROFILES = ("builder", "verifier")
EXPECTED_HUB_MCP_RO_TOOLS = [
    "hub_orient", "notebook_search", "notebook_read", "c1_read", "github_read",
    "graph_query", "graph_stats", "loop_runs", "loop_run_detail", "loop_graphs",
    "work_list", "work_get", "ontology_read", "facts_neighbors", "facts_path",
    "facts_blast_radius", "facts_contradictions", "rag_search",
    "chat_list_threads", "chat_read_thread", "approval_list",
    "gateway_policy_status", "gateway_list_tools", "hub_capability_list",
    "hub_capability_query", "lease_list", "glossary_check",
]
check(list(build.HUB_MCP_RO_TOOLS) == EXPECTED_HUB_MCP_RO_TOOLS and len(EXPECTED_HUB_MCP_RO_TOOLS) == 27,
      "HUB_MCP_RO_TOOLS matches the exact independent 27-tool read-only allowlist",
      list(build.HUB_MCP_RO_TOOLS))
check(all(yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()).get("mcp_servers") == {}
          for p in FORBIDDEN_MCP_PROFILES),
      "builder and verifier stay strictly mcp_servers: {} even before default has hub-mcp")
# Configure on-host hub-mcp on default (RFC 2606 dummy URL), add custom-ro on architect + force architect reinstall,
# and inject forbidden hub-mcp onto builder and verifier to verify fail-closed stripping.
TEST_HUB_URL = "https://mcp.example.invalid/mcp"
TEST_HUB_ENTRY = {
    "url": TEST_HUB_URL,
    "transport": "http",
    "auth": "oauth",
    "oauth": {"client_id": "hub-mcp", "flow": "browser", "scope": "openid profile email offline_access"},
    "timeout": 60,
}
def_cfg_path = cdata / "config.yaml"
def_doc = yaml.safe_load(def_cfg_path.read_text()) or {}
def_doc["mcp_servers"] = {"hub-mcp": copy.deepcopy(TEST_HUB_ENTRY)}
def_cfg_path.write_text(yaml.safe_dump(def_doc, sort_keys=False))
arch_cfg_path = cdata / "profiles/architect/config.yaml"
arch_doc = yaml.safe_load(arch_cfg_path.read_text()) or {}
arch_doc["mcp_servers"] = {"custom-ro": {"url": "https://custom.example.invalid/mcp"}}
arch_cfg_path.write_text(yaml.safe_dump(arch_doc, sort_keys=False))
(cdata / "profiles/architect/SOUL.md").write_text("stale architect soul forcing profile install\n")
for fp in FORBIDDEN_MCP_PROFILES:
    fcfg_path = cdata / "profiles" / fp / "config.yaml"
    fdoc = yaml.safe_load(fcfg_path.read_text()) or {}
    fdoc["mcp_servers"] = {"hub-mcp": copy.deepcopy(TEST_HUB_ENTRY), "other": {"url": "https://other.example.invalid/mcp"}}
    fcfg_path.write_text(yaml.safe_dump(fdoc, sort_keys=False))
r_mcp1, calls_mcp1 = native()
combined_mcp1 = r_mcp1.stdout + "\n" + r_mcp1.stderr
calls_mcp1_text = json.dumps(calls_mcp1)
expected_ro_hub = {**copy.deepcopy(TEST_HUB_ENTRY), "tools": {"include": list(EXPECTED_HUB_MCP_RO_TOOLS)}}
def_after = yaml.safe_load(def_cfg_path.read_text()) or {}
ro_after = {p: yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()) or {} for p in RO_MCP_PROFILES}
forb_after = {p: yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()) or {} for p in FORBIDDEN_MCP_PROFILES}
check(r_mcp1.returncode == 0 and
      "architect installed from its distribution" in r_mcp1.stdout and
      TEST_HUB_URL not in combined_mcp1 and "mcp.example.invalid" not in combined_mcp1 and
      "custom.example.invalid" not in combined_mcp1 and
      "mcp.example.invalid" not in calls_mcp1_text and "custom.example.invalid" not in calls_mcp1_text and
      def_after.get("mcp_servers") == {"hub-mcp": TEST_HUB_ENTRY} and
      all(ro_after[p].get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub for p in RO_MCP_PROFILES) and
      ro_after["architect"]["mcp_servers"].get("custom-ro") == {"url": "https://custom.example.invalid/mcp"} and
      all(forb_after[p].get("mcp_servers") == {} for p in FORBIDDEN_MCP_PROFILES),
      "architect/researcher/curator/ops derive read-only 27-tool hub-mcp and preserve custom MCPs across reinstall; builder/verifier are stripped to mcp_servers: {}; URL never in stdout/stderr/argv",
      (r_mcp1.stdout, r_mcp1.stderr[-600:], {p: d.get("mcp_servers") for p, d in forb_after.items()}))
r_mcp2, calls_mcp2 = native()
check(r_mcp2.returncode == 0 and "changed:" not in r_mcp2.stdout and
      not any(c[:2] == ["profile", "install"] or c[:2] == ["config", "set"] or c[2:4] == ["config", "set"] for c in calls_mcp2),
      "Pass 2 after hub-mcp persistence is idempotent (changed=0)", (r_mcp2.stdout, calls_mcp2))
# Drift: widening ops's hub-mcp (dropping tools.include) is tightened back; reinstalling researcher keeps RO hub-mcp.
ops_cfg_path = cdata / "profiles/ops/config.yaml"
ops_doc = yaml.safe_load(ops_cfg_path.read_text()) or {}
ops_doc["mcp_servers"]["hub-mcp"].pop("tools", None)
ops_cfg_path.write_text(yaml.safe_dump(ops_doc, sort_keys=False))
(cdata / "profiles/researcher/SOUL.md").write_text("reinstall researcher trigger\n")
r_mcp3, calls_mcp3 = native()
ops_after3 = yaml.safe_load(ops_cfg_path.read_text()) or {}
res_after3 = yaml.safe_load((cdata / "profiles/researcher/config.yaml").read_text()) or {}
check(r_mcp3.returncode == 0 and
      ops_after3.get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub and
      res_after3.get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub and
      "ops mcp_servers" in r_mcp3.stdout and "researcher installed from its distribution" in r_mcp3.stdout and
      not any(c[:2] == ["profile", "install"] and "ops" in json.dumps(c) for c in calls_mcp3),
      "widened hub-mcp on ops is tightened back to 27 RO tools without reinstall; reinstalled researcher retains RO hub-mcp",
      (r_mcp3.stdout, calls_mcp3))
r_mcp4, _ = native()
check(r_mcp4.returncode == 0 and "changed:" not in r_mcp4.stdout,
      "Pass 2 after drift repair is idempotent (changed=0)", r_mcp4.stdout)
# Failure-safety across interrupted runs: reinstall architect (with custom-ro), then abort on a later profile (curator symlink).
# Because architect's mcp_servers is staged into its install tar and verified immediately, custom-ro + RO hub-mcp survive the abort.
(cdata / "profiles/architect/SOUL.md").write_text("interrupted run reinstall trigger\n")
cur_dir = cdata / "profiles/curator"
cur_real = cdata / "profiles/curator.real-mcp-test"
cur_dir.rename(cur_real)
cur_dir.symlink_to(t)
r_mcp_abort, _ = native()
cur_dir.unlink()
cur_real.rename(cur_dir)
arch_after_abort = yaml.safe_load(arch_cfg_path.read_text()) or {}
check(r_mcp_abort.returncode != 0 and
      arch_after_abort.get("mcp_servers", {}).get("custom-ro") == {"url": "https://custom.example.invalid/mcp"} and
      arch_after_abort.get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub,
      "interrupted build after architect reinstall never loses architect's custom MCPs or RO hub-mcp",
      (r_mcp_abort.returncode, arch_after_abort.get("mcp_servers")))
# Explicitly disabled default hub-mcp propagates enabled: false to all four RO specialists.
def_doc["mcp_servers"]["hub-mcp"]["enabled"] = False
def_cfg_path.write_text(yaml.safe_dump(def_doc, sort_keys=False))
r_mcp_dis, _ = native()
ro_dis = {p: yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()) or {} for p in RO_MCP_PROFILES}
check(r_mcp_dis.returncode == 0 and
      all(ro_dis[p].get("mcp_servers", {}).get("hub-mcp", {}).get("enabled") is False for p in RO_MCP_PROFILES),
      "explicitly disabled default hub-mcp propagates enabled: false to all four RO specialists",
      {p: ro_dis[p].get("mcp_servers", {}).get("hub-mcp", {}).get("enabled") for p in RO_MCP_PROFILES})
# Fail-closed on invalid default hub-mcp: strips hub-mcp from specialists (never keeps stale valid entry) while keeping custom-ro.
def_doc["mcp_servers"]["hub-mcp"] = {"url": TEST_HUB_URL, "headers": {"Authorization": "Bearer leak"}}
def_cfg_path.write_text(yaml.safe_dump(def_doc, sort_keys=False))
r_mcp_inv, _ = native()
ro_inv = {p: yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()) or {} for p in RO_MCP_PROFILES}
check(r_mcp_inv.returncode == 0 and
      all("hub-mcp" not in (ro_inv[p].get("mcp_servers") or {}) for p in RO_MCP_PROFILES) and
      ro_inv["architect"].get("mcp_servers", {}).get("custom-ro") == {"url": "https://custom.example.invalid/mcp"},
      "invalid default hub-mcp fails closed by removing hub-mcp from specialists while preserving custom-ro",
      {p: ro_inv[p].get("mcp_servers") for p in RO_MCP_PROFILES})
# Restore valid default hub-mcp and verify MCP-specific symlink refusal on ops/config.yaml.
def_doc["mcp_servers"]["hub-mcp"] = copy.deepcopy(TEST_HUB_ENTRY)
def_cfg_path.write_text(yaml.safe_dump(def_doc, sort_keys=False))
r_mcp_rest, _ = native()
check(r_mcp_rest.returncode == 0 and
      all(yaml.safe_load((cdata / "profiles" / p / "config.yaml").read_text()).get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub
          for p in RO_MCP_PROFILES),
      "restoring valid default hub-mcp re-provisions RO hub-mcp onto all four specialists")
mcp_sym_victim = t / "mcp-symlink-victim.yaml"
mcp_sym_victim.write_text("untouched: true\n")
ops_cfg_backup = ops_cfg_path.read_text()
ops_cfg_path.unlink()
ops_cfg_path.symlink_to(mcp_sym_victim)
r_mcp_sym, _ = native()
ops_cfg_path.unlink()
ops_cfg_path.write_text(ops_cfg_backup)
check(r_mcp_sym.returncode != 0 and "symlink" in r_mcp_sym.stderr and
      mcp_sym_victim.read_text() == "untouched: true\n",
      "a symlinked profile config.yaml stops MCP sync fail-closed without touching the symlink target",
      (r_mcp_sym.returncode, r_mcp_sym.stderr[-400:]))
# Malformed YAML (syntax error, constructor ValueError e.g. !!int, and cyclic aliases) fails closed without disclosing YAML content/URLs.
YAML_SENTINEL = "secret-yaml-sentinel.example.invalid"
for label, target_cfg in (("default", def_cfg_path), ("architect", arch_cfg_path)):
    orig_yaml = target_cfg.read_text()
    for kind_label, bad_body, want_msg in (
        ("syntax error", f"mcp_servers:\n  hub-mcp:\n    url: [https://{YAML_SENTINEL}/mcp\n", "is not valid YAML"),
        ("constructor error", f"mcp_servers:\n  hub-mcp:\n    port: !!int {YAML_SENTINEL}\n", "is not valid YAML"),
        ("cyclic alias", f"mcp_servers:\n  custom: &loop\n    self: *loop\n    url: https://{YAML_SENTINEL}/mcp\n", "cyclic YAML reference"),
        ("cyclic !!pairs tuple", f"mcp_servers:\n  custom: &loop !!pairs [{{self: *loop}}, {{url: https://{YAML_SENTINEL}/mcp}}]\n", "cyclic YAML reference"),
    ):
        target_cfg.write_text(bad_body)
        r_bad_yaml, _ = native()
        target_cfg.write_text(orig_yaml)
        bad_yaml_out = r_bad_yaml.stdout + "\n" + r_bad_yaml.stderr
        check(r_bad_yaml.returncode != 0 and want_msg in r_bad_yaml.stderr and
              YAML_SENTINEL not in bad_yaml_out,
              f"malformed {label} config.yaml ({kind_label}) fails closed without disclosing YAML excerpts",
              (r_bad_yaml.returncode, bad_yaml_out[-400:]))
# Shared acyclic YAML aliases (DAG) validate in linear time without exponential blowup, and deep DAGs (>64) are still refused.
import time as _time
dag_yaml = "a0: &a0 [0]\n" + "".join(f"a{i}: &a{i} [*a{i-1}, *a{i-1}]\n" for i in range(1, 31))
t0_dag = _time.monotonic()
dag_doc = build._safe_load_mapping(dag_yaml, "dag-test")
dag_elapsed = _time.monotonic() - t0_dag
check(isinstance(dag_doc, dict) and dag_elapsed < 1.0 and build._same_value(dag_doc, copy.deepcopy(dag_doc)),
      "30-level shared YAML alias DAG validates and compares in linear time (<1s)", f"{dag_elapsed:.3f}s")
deep_dag_yaml = "a0: &a0 [0]\n" + "".join(f"a{i}: &a{i} [*a{i-1}, *a{i-1}]\n" for i in range(1, 66))
try:
    build._safe_load_mapping(deep_dag_yaml, "deep-dag")
    check(False, "65-level shared YAML alias DAG is refused by max nesting depth")
except SystemExit as exc:
    check("exceeds maximum nesting depth" in str(exc),
          "65-level shared YAML alias DAG is refused by max nesting depth", str(exc))
for leaf_label, leaf_yaml in (
    ("inline empty list", "root: " + "[" * 63 + "[]" + "]" * 63 + "\n"),
    ("pre-memoized empty alias", "empty: &empty []\nroot: " + "[" * 63 + "*empty" + "]" * 63 + "\n"),
    ("post-referenced empty anchor", "root: " + "[" * 63 + "&empty []" + "]" * 63 + "\nempty: *empty\n"),
):
    d_b64 = build._safe_load_mapping(leaf_yaml, "boundary-64")
    check(isinstance(d_b64, dict), f"depth-64 empty container ({leaf_label}) is accepted independent of alias order")
# Config-bearing write_config/profile install suppresses all raw stderr (even forged diagnostic prefixes) and never widens 0400/0600 permissions; staged tar uses 0600.
os.chmod(ops_cfg_path, 0o400)
ops_doc_perm = yaml.safe_load(ops_cfg_path.read_text()) or {}
ops_doc_perm["mcp_servers"]["hub-mcp"].pop("tools", None)
os.chmod(ops_cfg_path, 0o600)
ops_cfg_path.write_text(yaml.safe_dump(ops_doc_perm, sort_keys=False))
os.chmod(ops_cfg_path, 0o400)
r_mcp_perm, _ = native()
check(r_mcp_perm.returncode == 0 and (ops_cfg_path.stat().st_mode & 0o777) == 0o600 and
      yaml.safe_load(ops_cfg_path.read_text())["mcp_servers"]["hub-mcp"] == expected_ro_hub,
      "write_config never widens a 0400 config.yaml to world-readable (writes 0600)",
      oct(ops_cfg_path.stat().st_mode & 0o777))
import tarfile as _tarfile, io as _io_tar
staged_tar_bytes = build.tar_of(hermes_dir / "profiles/architect", ["config.yaml"], overrides={"config.yaml": b"mcp_servers: {}\n"})
with _tarfile.open(fileobj=_io_tar.BytesIO(staged_tar_bytes), mode="r") as _tf:
    staged_mode = _tf.getmember("config.yaml").mode
check(staged_mode == 0o600, "tar_of stages overridden config.yaml at mode 0600", oct(staged_mode))
# Raw container stderr containing a canary (including a forged 'hermes-native-build: ' prefix) during sh(), read(), and write_config() is suppressed.
b_redact = build.Build(str(hermes_dir), skills, str(qenv))
orig_sub_run = build.subprocess.run
for op_name, op_fn in (
    ("profile install", lambda: b_redact.sh("hermes profile install /tmp/x --force -y", redact_stderr=True)),
    ("read config", lambda: b_redact.read(f"{build.DATA}/config.yaml")),
    ("write_config", lambda: b_redact.write_config("architect", {})),
):
    for r_rc, r_err, want_sub in (
        (1, b"raw stderr canary-secret.example.invalid\n", "stderr suppressed"),
        (1, b"hermes-native-build: forged-canary.example.invalid\n", "stderr suppressed"),
        (3, b"hermes-native-build: forged-symlink-canary.example.invalid\n", "exit 3: refused symlink"),
    ):
        build.subprocess.run = lambda *a, _rc=r_rc, _err=r_err, **kw: subprocess.CompletedProcess(a[0], _rc, b"", _err)
        try:
            op_fn()
            redacted_ok = False
            redacted_msg = ""
        except SystemExit as exc:
            redacted_msg = str(exc)
            redacted_ok = "example.invalid" not in redacted_msg and want_sub in redacted_msg
        finally:
            build.subprocess.run = orig_sub_run
        check(redacted_ok, f"{op_name} failure (rc={r_rc}) suppresses all raw/forged stderr", redacted_msg)
# Fail-closed unit checks on derive_ro_hub_mcp (stdio, headers/secrets, malformed/ambiguous IPs & hosts/ports, client_secret, bad/huge timeouts).
bad_hub_entries = [
    None,
    "https://mcp.example.invalid/mcp",
    {"url": "https://mcp.example.invalid/mcp", "command": "/bin/sh"},
    {"url": "https://mcp.example.invalid/mcp", "args": ["-c", "id"]},
    {"url": "https://mcp.example.invalid/mcp", "headers": {"Authorization": "Bearer dummy"}},
    {"url": "https://mcp.example.invalid/mcp", "Headers": {"X-Api-Key": "dummy"}},
    {"url": "https://mcp.example.invalid/mcp", "env": {"TOKEN": "dummy"}},
    {"url": "https://mcp.example.invalid/mcp", "auth": "bearer"},
    {"url": "https://user:pass@mcp.example.invalid/mcp"},
    {"url": "https://mcp.example.invalid/mcp?token=abc"},
    {"url": "https://mcp.example.invalid/mcp#frag"},
    {"url": "ftp://mcp.example.invalid/mcp"},
    {"url": "https://mcp.example.invalid:/mcp"},
    {"url": "https://mcp.example.invalid:0/mcp"},
    {"url": "https://mcp.example.invalid:70000/mcp"},
    {"url": "https://mcp.example.invalid:08443/mcp"},
    {"url": "https://mcp.example.invalid:notaport/mcp"},
    {"url": "https://999.999.999.999/mcp"},
    {"url": "https://127.1/mcp"},
    {"url": "https://2130706433/mcp"},
    {"url": "https://[::1%bad!]/mcp"},
    {"url": "https://bad..host.invalid/mcp"},
    {"url": "https://-bad.invalid/mcp"},
    {"url": "https://bad_host.invalid/mcp"},
    {"url": "https://mcp.example.invalid" + "./mcp"},
    {"url": "https://mcp.example.invalid/mcp", "auth": "oauth", "oauth": {"client_id": "hub-mcp", "client_secret": "dummy"}},
    {"url": "https://mcp.example.invalid/mcp", "timeout": True},
    {"url": "https://mcp.example.invalid/mcp", "timeout": float("inf")},
    {"url": "https://mcp.example.invalid/mcp", "timeout": float("nan")},
    {"url": "https://mcp.example.invalid/mcp", "timeout": 10**400},
    {"url": "https://mcp.example.invalid/mcp", "timeout": 86401},
    {"url": "https://mcp.example.invalid/mcp", "timeout": 0},
]
check(all(build.derive_ro_hub_mcp(bad) is None for bad in bad_hub_entries),
      "derive_ro_hub_mcp fails closed on stdio, static headers/env/secrets, malformed hosts/ports, client_secret and invalid/oversized timeouts",
      [bad for bad in bad_hub_entries if build.derive_ro_hub_mcp(bad) is not None])
# When default has no hub-mcp, an unsafe hub-mcp on an RO profile is removed and a valid one is preserved with RO tools.
def_doc.pop("mcp_servers", None)
def_cfg_path.write_text(yaml.safe_dump(def_doc, sort_keys=False))
cur_cfg_path = cdata / "profiles/curator/config.yaml"
cur_doc = yaml.safe_load(cur_cfg_path.read_text()) or {}
cur_doc["mcp_servers"] = {"hub-mcp": {"url": TEST_HUB_URL, "command": "/bin/sh"}}
cur_cfg_path.write_text(yaml.safe_dump(cur_doc, sort_keys=False))
r_mcp5, _ = native()
cur_after5 = yaml.safe_load(cur_cfg_path.read_text()) or {}
arch_after5 = yaml.safe_load(arch_cfg_path.read_text()) or {}
check(r_mcp5.returncode == 0 and cur_after5.get("mcp_servers") == {} and
      arch_after5.get("mcp_servers", {}).get("hub-mcp") == expected_ro_hub,
      "without default hub-mcp, unsafe hub-mcp on curator is stripped while valid RO hub-mcp on architect is kept",
      (cur_after5.get("mcp_servers"), arch_after5.get("mcp_servers")))
r_mcp6, _ = native()
check(r_mcp6.returncode == 0 and "changed:" not in r_mcp6.stdout,
      "Pass 2 without default hub-mcp is idempotent (changed=0)", r_mcp6.stdout)
# central_hub_guard.sh boundary: live mem0.json and qdrant.env are blocked; Git profiles/*/mem0.json stays readable.
guard_script = role / "files/central_hub_guard.sh"
def guard_run(tool, field, value):
    payload = {"hook_event_name": "pre_tool_call", "tool_name": tool, "tool_input": {field: value}}
    return subprocess.run(["bash", str(guard_script)], input=json.dumps(payload), capture_output=True, text=True,
                          env={**os.environ, "HERMES_PYTHON": sys.executable})
for blocked_path in ("/opt/data/mem0.json", "/opt/data/profiles/researcher/mem0.json",
                     "/home/hermes/data/mem0.json", "/home/hermes/data/profiles/researcher/mem0.json",
                     "/home/hermes/.config/vps-apps/qdrant.env", "qdrant.env"):
    g = guard_run("read_file", "path", blocked_path)
    check(g.returncode == 2 and "central_hub_guard blocked" in g.stdout,
          f"central_hub_guard blocks live secret path {blocked_path}", (g.returncode, g.stdout, g.stderr))
for allowed_path in ("hosts/vps-apps/hermes/profiles/default/mem0.json",
                     "/opt/data/workspace/repos/central-hub/hosts/vps-apps/hermes/profiles/default/mem0.json"):
    g = guard_run("read_file", "path", allowed_path)
    check(g.returncode == 0 and not g.stdout.strip(),
          f"central_hub_guard allows repo mem0.json {allowed_path}", (g.returncode, g.stdout, g.stderr))
for blocked_cmd in ("cat /home/hermes/.config/vps-apps/qdrant.env", "cat /opt/data/profiles/researcher/mem0.json"):
    g = guard_run("terminal", "command", blocked_cmd)
    check(g.returncode == 2 and "central_hub_guard blocked" in g.stdout,
          f"central_hub_guard blocks command referencing {blocked_cmd}", (g.returncode, g.stdout))
g = guard_run("terminal", "command", "cat hosts/vps-apps/hermes/profiles/default/mem0.json")
check(g.returncode == 0 and not g.stdout.strip(),
      "central_hub_guard allows a read-only command on the Git profiles mem0.json", (g.returncode, g.stdout))
try:
    build.load_unique_yaml("ops-sre-diagnostics: [ops]\nops-sre-diagnostics: [default]\n", "skill-audiences.yaml")
    check(False, "duplicate keys in skill-audiences.yaml are refused")
except SystemExit as e:
    check("duplicate key" in str(e), "duplicate keys in skill-audiences.yaml are refused", e)
(cdata / "profiles/builder/plugins/.install-metadata.json.lock").write_text("")
(cdata / "profiles/builder/SOUL.md").write_text("edited by hand\n")
r3, calls3 = native()
check(r3.returncode == 0 and "builder installed from its distribution" in r3.stdout and
      (cdata / "profiles/builder/SOUL.md").read_text() == (hermes_dir / "profiles/builder/SOUL.md").read_text(),
      "a hand edit to builder is put back by reinstalling its distribution", (r3.stdout, r3.stderr[-1500:]))
bad_pack = t / "badpack.yaml"
bad_pack.write_text(yaml.safe_dump({"plugins": [{**pack["plugins"][0], "ref": "main"}]}))
try:
    build.load_pack(bad_pack)
    check(False, "an unpinned plugin is refused")
except SystemExit as e:
    check("40-character" in str(e), "an unpinned plugin is refused", e)
bad_alias = t / "badalias.yaml"
bad_alias.write_text(yaml.safe_dump({"plugins": [], "bundled": [{"name": "browser-browser-use", "profiles": ["default"]}],
                                     "absent": [], "disabled_bundled": ["browser-browseruse"]}))
try:
    build.load_pack(bad_alias)
    check(False, "alias overlap between wanted and disabled_bundled is refused")
except SystemExit as e:
    check("both wanted and disabled" in str(e), "alias overlap between wanted and disabled_bundled is refused", e)

# Stage 7: mem0.json is validated fail-closed against the pinned plugin's OSS schema.
base_mem = json.loads((hermes_dir / "profiles/researcher/mem0.json").read_text())
def bad_mem(mutate, want):
    cfg = json.loads(json.dumps(base_mem))
    mutate(cfg)
    try:
        build.validate_mem0_config(json.dumps(cfg), "researcher")
        check(False, f"mem0.json refused: {want}")
    except SystemExit as e:
        check(want in str(e), f"mem0.json refused: {want}", e)
bad_mem(lambda c: c.update(mode="platform"), "must enforce mode: oss")
bad_mem(lambda c: c.update(api_key="dummy"), "must not set api_key")
bad_mem(lambda c: c.update(host="http://cloud.invalid"), "must not set host")
bad_mem(lambda c: c["oss"]["llm"]["config"].update(openai_base_url="https://api." + "openai.com/v1"), "openai_base_url must be")
bad_mem(lambda c: c["oss"]["embedder"]["config"].update(embedding_dims=0), "embedding_dims")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(path="/tmp/other"), "needs exactly one of path or host and port")
for bad_host in ("qdrant.invalid", "HERMES-QDRANT", "hermes-qdrant.", "http://hermes-qdrant", "", None, ["hermes-qdrant"]):
    bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(host=bad_host), "must not set oss.vector_store.config.host")
for bad_port in (6334, "6333", 6333.0, True, None, [6333]):
    bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(port=bad_port), "server must be host hermes-qdrant and port 6333")
for gone in ("host", "port"):
    bad_mem(lambda c: c["oss"]["vector_store"]["config"].pop(gone), "server must be host hermes-qdrant and port 6333")
bad_mem(lambda c: [c["oss"]["vector_store"]["config"].pop(k) for k in ("host", "port")], "needs exactly one of path or host and port")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(url="http://hermes-qdrant:6333"), "unsupported key(s): url")
for bad_col in ("hermes_default", "hermes_curator", "mem0", "", None):
    bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(collection_name=bad_col), "collection_name must be hermes_researcher")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].pop("collection_name"), "collection_name must be hermes_researcher")
for bad_dims in (1536, "1024", 1024.0, True, None):
    bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(embedding_model_dims=bad_dims), "embedding_model_dims must be 1024")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].pop("embedding_model_dims"), "embedding_model_dims must be 1024")
def local_store(c, path):
    c["oss"]["vector_store"]["config"].pop("host")
    c["oss"]["vector_store"]["config"].pop("port")
    c["oss"]["vector_store"]["config"]["path"] = path
for who, good in (("researcher", "/opt/data/profiles/researcher/mem0_qdrant"), ("default", "/opt/data/mem0_qdrant")):
    cfg = json.loads((hermes_dir / "profiles" / who / "mem0.json").read_text())
    if who != "default":
        cfg = json.loads(json.dumps(base_mem))
    local_store(cfg, good)
    data_was, build.DATA = build.DATA, "/opt/data"
    try:
        build.validate_mem0_config(json.dumps(cfg), who)
        check(True, f"{who}: a local Qdrant path under the profile is still accepted")
    except SystemExit as e:
        check(False, f"{who}: a local Qdrant path under the profile is still accepted", e)
    build.DATA = data_was
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(URL="http://qdrant.invalid:6333"), "unsupported key(s): URL")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(api_key="dummy"), "must not set oss.vector_store.config.api_key")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(https=True), "unsupported key(s): https")
bad_mem(lambda c: c["oss"]["vector_store"]["config"].update(client="remote"), "unsupported key(s): client")
bad_mem(lambda c: c["oss"]["vector_store"].update(url="http://qdrant.invalid:6333"), "oss.vector_store has unsupported key(s): url")
bad_mem(lambda c: c["oss"]["vector_store"].update(config=[]), "must be qdrant with a config")
bad_mem(lambda c: c["oss"]["vector_store"].pop("config"), "must be qdrant with a config")
bad_mem(lambda c: local_store(c, "/opt/data/profiles/researcher/mem0_qdrant/../curator/mem0_qdrant"), "vector_store.config.path must be")
bad_mem(lambda c: local_store(c, "/opt/data/profiles/curator/mem0_qdrant"), "vector_store.config.path must be")
bad_mem(lambda c: local_store(c, "/opt/data/profiles/researcher/mem0_qdrant/"), "vector_store.config.path must be")
bad_mem(lambda c: local_store(c, "/opt/data/profiles/researcher/mem0_qdrant\x00"), "vector_store.config.path must be")
bad_mem(lambda c: local_store(c, 42), "vector_store.config.path must be")
bad_mem(lambda c: local_store(c, ["/opt/data/profiles/researcher/mem0_qdrant"]), "vector_store.config.path must be")
bad_mem(lambda c: c["oss"].pop("embedder"), "oss.embedder")
bad_mem(lambda c: c["oss"]["llm"]["config"].update(api_key="dummy"), "must not set oss.llm.config.api_key")
bad_mem(lambda c: c["oss"]["llm"]["config"].update(openai_api_key="dummy"), "must not set oss.llm.config.openai_api_key")
bad_mem(lambda c: c["oss"]["embedder"]["config"].update(openai_api_key="dummy"), "must not set oss.embedder.config.openai_api_key")
bad_mem(lambda c: c["oss"]["embedder"]["config"].update(model="text-embedding-3-small"), "is not in allowlist")
bad_mem(lambda c: c["oss"]["embedder"]["config"].update(embedding_dims=1), "must be 1024")
bad_mem(lambda c: c.update(extra_top="x"), "unsupported top-level key")
try:
    build.validate_mem0_config('{"mode": "oss", "mode": "oss"}', "researcher")
    check(False, "duplicate JSON keys in mem0.json are refused")
except SystemExit as e:
    check("duplicate JSON key" in str(e), "duplicate JSON keys in mem0.json are refused", e)
try:
    build.validate_mem0_config("{", "researcher")
    check(False, "invalid JSON mem0.json is refused")
except SystemExit as e:
    check("not valid JSON" in str(e), "invalid JSON mem0.json is refused", e)
bad_root = t / "badroot-mem0"
import shutil
shutil.copytree(hermes_dir, bad_root)
(bad_root / "profiles/researcher/mem0.json").unlink()
try:
    build.Build(str(bad_root), skills, str(qenv)).load_memory_configs()
    check(False, "a profile selecting mem0 with no mem0.json is refused")
except SystemExit as e:
    check("selects mem0 but has no mem0.json" in str(e), "a profile selecting mem0 with no mem0.json is refused", e)
shutil.copy2(hermes_dir / "profiles/researcher/mem0.json", bad_root / "profiles/builder/mem0.json")
try:
    build.Build(str(bad_root), skills, str(qenv)).load_memory_configs()
    check(False, "mem0.json on a baseline profile is refused")
except SystemExit as e:
    check("memory.provider is not mem0" in str(e), "mem0.json on a baseline profile is refused", e)
(bad_root / "profiles/builder/mem0.json").unlink()
mut_url = json.loads(json.dumps(base_mem))
mut_url["oss"]["vector_store"]["config"]["port"] = 6334
(bad_root / "profiles/researcher/mem0.json").write_text(json.dumps(mut_url))
try:
    build.Build(str(bad_root), skills, str(qenv)).load_memory_configs()
    check(False, "a mem0.json with another qdrant port is refused before any profile changes")
except SystemExit as e:
    check("server must be host hermes-qdrant and port 6333" in str(e),
          "a mem0.json with another qdrant port is refused before any profile changes", e)
shutil.copy2(hermes_dir / "profiles/researcher/mem0.json", bad_root / "profiles/researcher/mem0.json")
bad_pack_mem = build.load_pack(hermes_dir / "hermes-pack.yaml")
bm = build.Build(str(bad_root), skills, str(qenv))
bm.memory = bm.load_memory_configs()
bad_pack_mem["plugins"] = [p for p in bad_pack_mem["plugins"] if p["dir"] != "mem0"]
try:
    bm.check_memory_pack(bad_pack_mem)
    check(False, "a missing mem0 plugin pin is refused")
except SystemExit as e:
    check("needs exactly one mem0 plugin" in str(e), "a missing mem0 plugin pin is refused", e)


# Regression tests for the review fixes (Codex review of PR #1251).
outside2 = t / "outside2"
outside2.mkdir()
(outside2 / "keep.txt").write_text("outside\n")
def untouched():
    return sorted(x.name for x in outside2.iterdir()) == ["keep.txt"] and (outside2 / "keep.txt").read_text() == "outside\n"
# Fix 5: a failed docker exec (exit 125) stops the build; it is never read as "no data" or "settled".
(t / "docker-fail").write_text("")
r5, c5 = native()
check(r5.returncode != 0 and "no Hermes data yet" not in r5.stdout and "changed:" not in r5.stdout,
      "fix 5: docker exit 125 makes hermes-native-build fail non-zero (fail closed)", (r5.returncode, r5.stdout, r5.stderr[-400:]))
(t / "docker-fail").unlink()
# Fix 1: a symlinked skills folder, a symlinked skill folder, a symlinked marker and a symlinked SOUL.md are refused.
bsk = cdata / "profiles/builder/skills"
bsk.rename(t / "builder-skills-real")
bsk.symlink_to(outside2)
r1, _ = native()
check(r1.returncode != 0 and "symlink" in r1.stderr and untouched(),
      "fix 1: a symlinked profile skills folder stops the build, writing nothing through it", r1.stderr[-400:])
bsk.unlink()
(t / "builder-skills-real").rename(bsk)
gh = bsk / "software-development/github"
import shutil
shutil.rmtree(gh)
gh.symlink_to(outside2)
r1b, _ = native()
check(r1b.returncode != 0 and "symlink" in r1b.stderr and untouched() and gh.is_symlink(),
      "fix 1: a symlinked skill folder is refused, not followed, replaced or removed through", r1b.stderr[-400:])
gh.unlink()
r1c, _ = native()
check(r1c.returncode == 0 and gh.is_dir() and not gh.is_symlink() and (gh / "SKILL.md").is_file(),
      "fix 1: the skill is rebuilt as a real folder once the symlink is gone", r1c.stderr[-400:])
soul = cdata / "SOUL.md"
soul.unlink()
soul.symlink_to(outside2 / "keep.txt")
r1d, _ = native()
check(r1d.returncode != 0 and "symlink" in r1d.stderr and untouched() and soul.is_symlink(),
      "fix 1: a symlinked default SOUL.md is refused; nothing is written through it", r1d.stderr[-400:])
soul.unlink()
check(native()[0].returncode == 0 and soul.is_file() and not soul.is_symlink() and
      not list(cdata.glob("*.tmp")) and not list(cdata.glob(".hnb-*")),
      "fix 1: SOUL.md is written atomically under a random O_EXCL name, no predictable .tmp is left")
fsops = build.FSOPS
check("O_EXCL" in fsops and "O_NOFOLLOW" in fsops and ".tmp" not in fsops and "dir_fd" in fsops,
      "fix 1: every in-container write uses O_CREAT|O_EXCL|O_NOFOLLOW and dir_fd, no predictable temp name")
# Fix 6: a matching .install-metadata.json revision with a missing or empty plugin folder reinstalls the plugin.
hs = cdata / "profiles/verifier/plugins/hermes-security"
shutil.rmtree(hs)
r6, c6 = native()
check(r6.returncode == 0 and ["-p", "verifier", "plugins", "install", "hermes-security", "--ref", refs["hermes-security"]["ref"],
                              "--enable", "--yes-deps", "--force"] in c6,
      "fix 6: metadata at the pin but the plugin folder missing reinstalls it (with --force)", c6)
(cdata / "plugins/write-gate").mkdir(exist_ok=True)
for x in (cdata / "plugins/write-gate").iterdir():
    shutil.rmtree(x) if x.is_dir() else x.unlink()
r6b, c6b = native()
check(r6b.returncode == 0 and any(c[:3] == ["plugins", "install", "write-gate"] for c in c6b),
      "fix 6: an empty plugin folder with a matching record is reinstalled", c6b)
r6c, c6c = native()
check(r6c.returncode == 0 and "changed:" not in r6c.stdout and not any("install" in c for c in c6c),
      "fix 6: and the next run is quiet again", r6c.stdout)
# Fix 6: `hermes plugins remove` takes only the name and never prompts (verified in /opt/hermes, see the receipt).
check(all(c[3:] == [] for c in calls if c[:2] == ["plugins", "remove"]) and
      all(len(c) == 3 for c in calls if c[:2] == ["plugins", "remove"]),
      "fix 6: plugins remove is called with the name only", [c for c in calls if "remove" in c])

# Fix 2: the inspector script is removed only through real folders, and only when it is a regular file.
gl = yaml.safe_load((role / "tasks/hermes_host.yml").read_text())
gnames = [x.get("name") for x in gl]
rm_task = gl[gnames.index("The Webapp inspector's script removed without following a symlink")]
check(not any("hermes_webapp_inspector.py" in json.dumps(x.get("ansible.builtin.file", {})) for x in gl) and
      gl[gnames.index("Read Hermes's home, data, hooks and workspace bin folders")]["loop"][:2] == ["", "/data"],
      "fix 2: no file-module delete through data/scripts; home and data are checked for symlinks first")
rm_code = rm_task["ansible.builtin.command"]["argv"][3]
def rm_run(home):
    return subprocess.run([sys.executable, "-I", "-c", rm_code, str(home)], capture_output=True, text=True)
hh = t / "hh"
(hh / "data/scripts").mkdir(parents=True)
(hh / "data/scripts/hermes_webapp_inspector.py").write_text("x")
rr = rm_run(hh)
check(rr.returncode == 0 and "changed: removed" in rr.stdout and not (hh / "data/scripts/hermes_webapp_inspector.py").exists(),
      "fix 2: a regular inspector script is removed", rr.stderr)
rr = rm_run(hh)
check(rr.returncode == 0 and "changed" not in rr.stdout, "fix 2: and a second run changes nothing")
(outside2 / "hermes_webapp_inspector.py").write_text("victim\n")
(hh / "data/scripts").rmdir()
(hh / "data/scripts").symlink_to(outside2)
rr = rm_run(hh)
check(rr.returncode != 0 and "refusing" in rr.stderr and (outside2 / "hermes_webapp_inspector.py").read_text() == "victim\n",
      "fix 2: a symlinked scripts folder stops the removal; the file it points at survives", rr.stderr)
(hh / "data/scripts").unlink()
(hh / "data").rename(t / "hh-data")
(hh / "data").symlink_to(outside2)
(outside2 / "scripts").mkdir()
(outside2 / "scripts/hermes_webapp_inspector.py").write_text("victim\n")
rr = rm_run(hh)
check(rr.returncode != 0 and (outside2 / "scripts/hermes_webapp_inspector.py").exists(),
      "fix 2: a symlinked data folder stops it too", rr.stderr)
(hh / "data").unlink()
(t / "hh-data").rename(hh / "data")
(hh / "data/scripts").mkdir()
(hh / "data/scripts/hermes_webapp_inspector.py").symlink_to(outside2 / "hermes_webapp_inspector.py")
rr = rm_run(hh)
check(rr.returncode != 0 and (hh / "data/scripts/hermes_webapp_inspector.py").is_symlink() and
      (outside2 / "hermes_webapp_inspector.py").read_text() == "victim\n",
      "fix 2: a symlink in place of the script is refused, not followed", rr.stderr)
shutil.rmtree(outside2 / "scripts")
(outside2 / "hermes_webapp_inspector.py").unlink()

# Fix 3: worktree-pr.sh removes only a real child of the worktrees folder.
ws = t / "ws"
(ws / "repos/central-hub").mkdir(parents=True)
g = lambda *a: subprocess.run(["git", "-C", str(ws / "repos/central-hub"), *a], capture_output=True, text=True)
g("init", "-q", "-b", "main"); g("-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "x")
wpr = role / "files/worktree-pr.sh"
def wt(*a):
    return subprocess.run(["bash", str(wpr), *a], capture_output=True, text=True,
                          env={**os.environ, "WORKSPACE_ROOT": str(ws), "AGENT_NAME": "builder"})
made = wt("create", "central-hub", "feat/x")
wdir = Path(made.stdout.strip())
check(made.returncode == 0 and wdir.parent == (ws / "worktrees").resolve(), "fix 3: create makes a worktree under worktrees/",
      made.stderr)
(ws / "worktrees/evil").symlink_to(outside2)
for label, arg in (("an empty path", ""), ("/", "/"), ("..", str(ws / "worktrees/..")), (".", str(ws / "worktrees/.")),
                   ("a path outside worktrees/", str(outside2)), ("the worktrees folder itself", str(ws / "worktrees")),
                   ("a symlinked child", str(ws / "worktrees/evil")), ("a grandchild", str(wdir / "sub")),
                   ("a .. escape", str(ws / "worktrees/../repos"))):
    rr = wt("cleanup", "central-hub", arg)
    check(rr.returncode != 0 and untouched() and (ws / "repos/central-hub/.git").exists() and wdir.is_dir(),
          f"fix 3: cleanup refuses {label} and removes nothing", rr.stderr)
rr = wt("cleanup", "../repos", str(wdir))
check(rr.returncode != 0 and wdir.is_dir(), "fix 3: a repo name outside the allowlist is refused", rr.stderr)
(ws / "worktrees/evil").unlink()
rr = wt("cleanup", "central-hub", str(wdir), "feat/x")
check(rr.returncode == 0 and not wdir.exists() and untouched(), "fix 3: a real worktree child is removed", rr.stderr)
stray = ws / "worktrees/stray"
(stray / "d").mkdir(parents=True)
rr = wt("cleanup", "central-hub", str(stray))
check(rr.returncode == 0 and not stray.exists(), "fix 3: a validated non-worktree child is still cleaned up", rr.stderr)

# Fix 4: the notebook sync grants no world-read, keeps .git out of every copy, and app copies are 0750/0640.
sync = (role / "templates/sync-agent-notebook.sh.j2").read_text()
body = "\n".join(l for l in sync.splitlines() if not l.lstrip().startswith("#"))
check("a+r" not in body and "o+r" not in body and "a+rX" not in body and "0444" not in body and
      'chmod -R u=rwX,go= "$MIRROR"' in body and "--exclude=.git" in body.split("tar -C", 1)[1] and
      "--exclude=.git" in body.split("rsync", 1)[1] and "--chmod=D0750,F0640" in body and
      "chmod -R u=rwX,g=rX,o=" in body and 'runuser -u "$user" -- rsync' in body and
      not re.search(r"runuser -u \S+ -- (rsync|tar|install)[^\n]*\$MIRROR", body),
      "fix 4: mirror root-only, no world-read, no .git in the copies, 0750/0640 copies, app users never read the mirror")
rendered = t / "sync.sh"
rendered.write_text(re.sub(r"\{\{[^}]*\}\}", "X", sync))
check(subprocess.run(["bash", "-n", str(rendered)]).returncode == 0, "fix 4: the rendered sync script parses")

# Round 2, fix 1: profile reads and the profile install refuse a symlinked profiles/ or profiles/<name>.
bsrc = (role / "files/hermes-native-build.py").read_text()
rd = bsrc.split("    def read(self, path):", 1)[1].split("    def fsops", 1)[0]
check('self.fsops("read"' in rd and "cat " not in rd and "[ -f" not in bsrc.split("def run(self):", 1)[1],
      "r2 fix 1: every profile read goes through FSOPS's O_NOFOLLOW/dir_fd walk, not cat or [ -f ]")
pr = bsrc.split("def profiles(self):", 1)[1]
check(0 <= pr.find('self.fsops("guard", self.home(name))') < pr.find("hermes profile install"),
      "r2 fix 1: the symlink check on profiles/<name> runs before hermes profile install --force")
outside3 = t / "outside3"
(outside3 / "builder").mkdir(parents=True)
(outside3 / "builder/config.yaml").write_text("model: {}\n")
(outside3 / "builder/SOUL.md").write_text("victim\n")
def fs(*a):
    return subprocess.run([sys.executable, "-I", "-c", build.FSOPS, *a], capture_output=True, text=True, env={**os.environ, "OPT_OUT": ""})
for label, link, target in (("profiles/builder", cdata / "profiles/builder", outside3 / "builder"),
                            ("profiles/", cdata / "profiles", outside3)):
    real = link.with_name(link.name + ".real")
    link.rename(real)
    link.symlink_to(target)
    open(calls_log, "w").close()
    rr, cc = native()
    g1 = fs("guard", str(cdata / "profiles/builder"))
    g2 = fs("read", str(cdata / "profiles/builder"), "config.yaml")
    check(rr.returncode != 0 and not any(c[:2] == ["profile", "install"] for c in cc) and
          (outside3 / "builder/SOUL.md").read_text() == "victim\n" and g1.returncode == 3 and g2.returncode == 3
          and "F" not in g2.stdout[:1],
          f"r2 fix 1: a symlinked {label} stops the build before any read or profile install", (rr.stderr[-400:], cc))
    link.unlink()
    real.rename(link)
check(fs("guard", str(cdata / "profiles/nobody")).returncode == 0 and
      fs("read", str(cdata / "profiles/nobody"), "config.yaml").stdout == "N",
      "r2 fix 1: a profile not made yet reads as absent; the guard lets it be installed")

# Round 2, fix 2: a symlinked worktrees folder, workspace or ancestor is never trusted as the removal base.
ws2 = t / "ws2"
r2repo = ws2 / "repos/central-hub"
r2repo.mkdir(parents=True)
subprocess.run(["git", "init", "-q", "-b", "main", str(r2repo)], check=True)
subprocess.run(["git", "-C", str(r2repo), "config", "user.email", "t@example.test"], check=True)
subprocess.run(["git", "-C", str(r2repo), "config", "user.name", "t"], check=True)
(r2repo / "README.md").write_text("x\n")
subprocess.run(["git", "-C", str(r2repo), "add", "README.md"], check=True)
subprocess.run(["git", "-C", str(r2repo), "commit", "-q", "-m", "init"], check=True)
victim = t / "victim-tree"
(victim / "child/keep").mkdir(parents=True)
(ws2 / "worktrees").symlink_to(victim)
def wt2(root, *a):
    return subprocess.run(["bash", str(wpr), *a], capture_output=True, text=True,
                          env={**os.environ, "WORKSPACE_ROOT": str(root), "AGENT_NAME": "builder"})
rr = wt2(ws2, "cleanup", "central-hub", str(ws2 / "worktrees/child"))
check(rr.returncode != 0 and (victim / "child/keep").is_dir() and "symlinked" in rr.stderr,
      "r2 fix 2: a symlinked WORKTREES_DIR is refused; nothing behind it is removed", rr.stderr)
rr = wt2(ws2, "create", "central-hub", "feat/y")
check(rr.returncode != 0 and "symlinked" in rr.stderr and sorted(x.name for x in victim.iterdir()) == ["child"],
      "r2 fix 2: create refuses a symlinked WORKTREES_DIR via check_base (not missing .git)", rr.stderr)
(ws2 / "worktrees").unlink()
(ws2 / "worktrees").mkdir()
(ws2 / "worktrees/child").mkdir()
wsl = t / "ws-link"
wsl.symlink_to(ws2)
rr = wt2(wsl, "cleanup", "central-hub", str(wsl / "worktrees/child"))
check(rr.returncode != 0 and "symlinked" in rr.stderr and (ws2 / "worktrees/child").is_dir(),
      "r2 fix 2: a symlinked WORKSPACE_ROOT (an ancestor of worktrees/) is refused", rr.stderr)
rr = wt2(wsl, "create", "central-hub", "feat/y")
check(rr.returncode != 0 and "symlinked" in rr.stderr and sorted(x.name for x in (ws2 / "worktrees").iterdir()) == ["child"],
      "r2 fix 2: create refuses a symlinked WORKSPACE_ROOT too", rr.stderr)
wsrc = wpr.read_text()
sb = wsrc.split("safe_worktree() {", 1)[1]
check(0 <= sb.find("check_base") < sb.find("cd -P"), "r2 fix 2: the [ -L ] walk runs before any cd -P")

# Round 2, fix 3: umask 077 before the clone and any mktemp; .git already in a copy is deleted.
lines = [l.strip() for l in sync.splitlines()]
um = lines.index("umask 077") if "umask 077" in lines else 10**6
check(um < min(i for i, l in enumerate(lines) if "git -c core.symlinks=false clone" in l or "mktemp" in l),
      "r2 fix 3: umask 077 is set before git clone and mktemp")
rl = body.split('runuser -u "$user" -- rsync', 1)[1].split('"$dst/"', 1)[0]
check("--delete-excluded" in rl and "--delete " in rl and "--exclude=.git" in rl,
      "r2 fix 3: the copy rsync runs --delete --delete-excluded --exclude=.git")
if shutil.which("rsync"):
    src3, dst3 = t / "rs-src", t / "rs-dst"
    (src3 / "03-areas").mkdir(parents=True); (src3 / "03-areas/a.md").write_text("a\n")
    (dst3 / ".git").mkdir(parents=True); (dst3 / ".git/config").write_text("x\n")
    rr = subprocess.run(["rsync", "-rt", "--no-links", "--delete", "--delete-excluded", "--exclude=.git",
                         f"{src3}/", f"{dst3}/"], capture_output=True, text=True)
    check(rr.returncode == 0 and not (dst3 / ".git").exists() and (dst3 / "03-areas/a.md").is_file(),
          "r2 fix 3: a .git already in the destination is deleted by the sync's rsync flags", rr.stderr)

# Round 2, fix 4: docker.yml's ownership hand-over skips every path hermes_host.yml keeps root-owned.
dtasks = yaml.safe_load((role / "tasks/docker.yml").read_text())
look = next(x for x in dtasks if x.get("name") == "Look for a file in Hermes's data folder the hermes user does not own")
hand = next(x for x in dtasks if x.get("name") == "Hand Hermes's data folder to the hermes user")
la, ha = look["ansible.builtin.command"]["argv"], hand["ansible.builtin.command"]["argv"]
pruned = lambda a: {a[i + 1] for i, x in enumerate(a[:a.index("-prune")]) if x == "-path"}
htasks = yaml.safe_load((role / "tasks/hermes_host.yml").read_text())
rootowned = set()
for x in htasks:
    for mod in ("ansible.builtin.copy", "ansible.builtin.file", "ansible.builtin.template"):
        m = x.get(mod) or {}
        d = str(m.get("dest") or m.get("path") or "")
        if m.get("owner") == "root" and "}}/data/" in d:
            rootowned.add("/home/hermes/data/" + d.split("}}/data/", 1)[1])
covered = lambda a: all(any(r == q or r.startswith(q + "/") for q in pruned(a)) for r in rootowned)
check(rootowned >= {"/home/hermes/data/hooks", "/home/hermes/data/hooks/central_hub_guard.sh",
                    "/home/hermes/data/workspace/bin/worktree-pr.sh"} and covered(la) and covered(ha) and
      "-R" not in ha and "chown" in ha and "-h" in ha and la[:la.index("-prune")] == ha[:ha.index("-prune")],
      "r2 fix 4: both ownership tasks prune every root-owned path hermes_host.yml writes; chown -h, never -R", (rootowned, la, ha))
fd4 = t / "own"
(fd4 / "hooks").mkdir(parents=True); (fd4 / "hooks/central_hub_guard.sh").write_text("")
(fd4 / "workspace/bin").mkdir(parents=True); (fd4 / "workspace/bin/worktree-pr.sh").write_text("")
fa = [str(fd4) if x == "/home/hermes/data" else x.replace("/home/hermes/data", str(fd4)) for x in la]
fa = ["0" if x == "hermes" else x for x in fa]   # uid/gid 0: every fixture file (ours) reads as foreign
fa = [x for x in fa if x != "-quit"]
found = set(subprocess.run(fa, capture_output=True, text=True).stdout.split())
check(str(fd4 / "hooks/central_hub_guard.sh") not in found and str(fd4 / "hooks") not in found and
      str(fd4 / "workspace/bin/worktree-pr.sh") not in found and str(fd4 / "workspace/bin") in found,
      "r2 fix 4: the guard and worktree-pr.sh never count as foreign, so a second apply neither chowns nor recreates Hermes", found)
recreate = next(x for x in dtasks if x.get("name") == "Make Hermes's container again after its data folder changed owner")
check("vps_app_host_hermes_foreign.stdout" in recreate["when"], "r2 fix 4: Hermes is recreated only when the pruned look found a file")

# (c) The sandbox task and pre-compose read-only bind source folder creation.
tasks = yaml.safe_load((role / "tasks/docker.yml").read_text())
names = [x.get("name") for x in tasks]
ro_dirs_task = tasks[names.index("Hermes's read-only bind source folders created without following a symlink")]
check(names.index(ro_dirs_task["name"]) < names.index("Bring the project up"),
      "all seven Hermes read-only bind host folders are created before docker compose up")
ro_dirs_code = ro_dirs_task["ansible.builtin.command"]["argv"][3]
ro_home = t / "ro-home"
(ro_home / "data").mkdir(parents=True)
import pwd as _pwd
_cur_user = _pwd.getpwuid(os.getuid()).pw_name
ro_dirs_code_test = ro_dirs_code.replace('pwd.getpwnam("hermes")', f'pwd.getpwnam({_cur_user!r})')
r_ro1 = subprocess.run([sys.executable, "-I", "-c", ro_dirs_code_test, str(ro_home)], capture_output=True, text=True)
want_rel_dirs = ("knowledge/agent-notebook", "knowledge/graphify-out", "knowledge/interoperable-context",
                 "workspace/repos", "workspace/worktrees", "workspace/pr-bundles", "kanban/attachments")
r_ro2 = subprocess.run([sys.executable, "-I", "-c", ro_dirs_code_test, str(ro_home)], capture_output=True, text=True)
check(r_ro1.returncode == 0 and "changed:" in r_ro1.stdout and
      all((ro_home / "data" / d).is_dir() and not (ro_home / "data" / d).is_symlink() for d in want_rel_dirs) and
      r_ro2.returncode == 0 and "changed:" not in r_ro2.stdout,
      "pre-compose task creates all seven Hermes read-only bind host folders once and is idempotent",
      (r_ro1.returncode, r_ro1.stdout, r_ro1.stderr, r_ro2.stdout))
shutil.rmtree(ro_home / "data/knowledge")
(ro_home / "data/knowledge").symlink_to(t)
r_ro_sym = subprocess.run([sys.executable, "-I", "-c", ro_dirs_code_test, str(ro_home)], capture_output=True, text=True)
check(r_ro_sym.returncode != 0 and "symlink" in r_ro_sym.stderr,
      "pre-compose read-only bind folder task refuses symlinked data subdirectories fail-closed", r_ro_sym.stderr)

# Verify post-compose kernel (st_dev, st_ino) + mountinfo ro verification runs immediately after EVERY Hermes
# start/recreate (in tasks/docker.yml, vps-apply.py, and vps-backup.py, even on Compose failure) and confirms containment.
verify_ro_tasks = yaml.safe_load((role / "tasks/hermes_verify_ro_mounts.yml").read_text())
verify_ro_task = verify_ro_tasks[0]
verify_ro_script = role / "files/hermes-verify-ro-mounts.py"
main_tasks = yaml.safe_load((role / "tasks/main.yml").read_text())
install_verify = [x for x in main_tasks if (x.get("ansible.builtin.copy") or {}).get("src") == "hermes-verify-ro-mounts.py"]
check(len(install_verify) == 1 and install_verify[0]["ansible.builtin.copy"].get("mode") == "0700" and
      verify_ro_task["ansible.builtin.command"]["argv"][:3] == ["python3", "-I", "{{ vps_app_host_hermes_ro_verify_path }}"] and
      names[names.index("Bring the project up") + 1] == "Verify Hermes read-only bind mounts immediately after compose up" and
      names[names.index("Bring the project up") + 2] == "Fail if bringing the Compose project up failed" and
      names[names.index("Make Hermes's container again after its data folder changed owner") + 1] == "Verify Hermes read-only bind mounts after owner-handover recreate" and
      names[names.index("Restart Hermes after enabling gateway Webapp") + 1] == "Verify Hermes read-only bind mounts after gateway Webapp recreate" and
      tasks[names.index("Bring the project up")].get("failed_when") is False and
      tasks[names.index("Make Hermes's container again after its data folder changed owner")].get("failed_when") is False and
      tasks[names.index("Restart Hermes after enabling gateway Webapp")].get("failed_when") is False,
      "shared root-only hermes-verify-ro-mounts runs immediately after every compose up/recreate even on failure",
      (install_verify, verify_ro_task["ansible.builtin.command"]["argv"]))
verify_ro_code = verify_ro_script.read_text()
v_home = t / "verify-ro-home"
(v_home / "data").mkdir(parents=True)
for rel in want_rel_dirs:
    (v_home / "data" / rel).mkdir(parents=True, exist_ok=True)
v_proc = t / "fake-proc"
v_pid = v_proc / "4242"
v_root = v_pid / "root" / "opt" / "hermes-ro"
v_root.mkdir(parents=True)
ro_map = (
    ("knowledge/agent-notebook", "agent-notebook"),
    ("knowledge/graphify-out", "graphify-out"),
    ("knowledge/interoperable-context", "interoperable-context"),
    ("workspace/repos", "repos"),
    ("workspace/worktrees", "worktrees"),
    ("workspace/pr-bundles", "pr-bundles"),
    ("kanban/attachments", "kanban-attachments"),
)
v_bin = t / "verify-ro-bin"
v_bin.mkdir()
v_stop_log = t / "verify-ro-stop.log"
v_mode_file = t / "verify-ro-mode"
(v_bin / "docker").write_text(f"""#!{sys.executable}
import sys, time
from pathlib import Path
mode = Path({str(v_mode_file)!r}).read_text().strip() if Path({str(v_mode_file)!r}).exists() else "ok"
if sys.argv[1:3] == ["inspect", "-f"]:
    fmt = sys.argv[3]
    if "State.Pid" in fmt:
        if mode == "inspect_timeout":
            time.sleep(5)
        if mode == "not_running":
            print("false 0")
            sys.exit(0)
        if mode == "absent":
            sys.stderr.write("Error: No such object: hermes\\n")
            sys.exit(1)
        if mode == "bad_pid_stop_fails":
            print("true 0")
            sys.exit(0)
        print("true 4242")
        sys.exit(0)
    if "State.Running" in fmt:
        if mode == "absent":
            sys.stderr.write("Error: No such object: hermes\\n")
            sys.exit(1)
        if mode == "bad_utf8_post_inspect":
            sys.stdout.buffer.write(b"\\xff\\xfefalse\\n")
            sys.exit(0)
        if mode == "ambiguous_absent_post_inspect":
            sys.stderr.write("Warning: no such object\\nCannot connect to the Docker daemon\\n")
            sys.exit(1)
        print("true" if mode == "stop_still_running" else "false")
        sys.exit(0)
if sys.argv[1:3] == ["stop", "hermes"]:
    Path({str(v_stop_log)!r}).write_text("stopped\\n")
    if mode == "bad_utf8_stop_fail":
        sys.stderr.buffer.write(b"\\xff\\xfestop error\\n")
        sys.exit(1)
    sys.exit(1 if mode == "bad_pid_stop_fails" else 0)
sys.exit(2)
""")
(v_bin / "docker").chmod(0o755)
v_env = {**os.environ, "PATH": f"{v_bin}:{os.environ.get('PATH', '')}"}
v_code_same = verify_ro_code.replace(
    'cfd = open_chain(croot_fd, ("opt", "hermes-ro", name), f"container {target}")',
    'cfd = open_chain(data_fd, rel, f"container {target}")',
)
(v_pid / "mountinfo").write_text("\n".join(
    f"100 1 8:1 / /opt/hermes-ro/{name} ro,relatime - ext4 /dev/sda1 rw" for _, name in ro_map
) + "\n")
v_mode_file.write_text("ok")
r_v_ok = subprocess.run([sys.executable, "-I", "-c", v_code_same, str(v_home), "true", str(v_proc)],
                        capture_output=True, text=True, env=v_env)
check(r_v_ok.returncode == 0 and not v_stop_log.exists(),
      "post-compose mount verification passes when all seven /opt/hermes-ro/* mounts match host inodes and mountinfo ro",
      (r_v_ok.returncode, r_v_ok.stderr))
# Symlink-swap race: container mounted a different directory (different inode) at /opt/hermes-ro/agent-notebook!
for _, name in ro_map:
    (v_root / name).mkdir(exist_ok=True)
r_v_swap = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                          capture_output=True, text=True, env=v_env)
check(r_v_swap.returncode == 10 and "dev:ino mismatch" in r_v_swap.stderr and
      "container stopped and confirmed" in r_v_swap.stderr and v_stop_log.exists(),
      "post-compose mount verification detects symlink-swap inode mismatch, stops hermes, and exits 10 (contained)",
      (r_v_swap.returncode, r_v_swap.stderr, v_stop_log.exists()))
v_stop_log.unlink()
# Failed stop: docker stop returns 1 -> must exit 20 and report CONTAINMENT FAILED, never claim container stopped.
v_mode_file.write_text("bad_pid_stop_fails")
r_v_failstop = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                              capture_output=True, text=True, env=v_env)
check(r_v_failstop.returncode == 20 and "CONTAINMENT FAILED" in r_v_failstop.stderr and
      "container stopped and confirmed" not in r_v_failstop.stderr and v_stop_log.exists(),
      "failed docker stop exits 20 and reports CONTAINMENT FAILED instead of claiming hermes stopped",
      (r_v_failstop.returncode, r_v_failstop.stderr))
v_stop_log.unlink()
# Malformed UTF-8 emitted by failing docker stop -> must exit 20 (CONTAINMENT FAILED), never crash rc=1.
v_mode_file.write_text("bad_utf8_stop_fail")
r_v_utf8_stop = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                               capture_output=True, text=True, env=v_env)
check(r_v_utf8_stop.returncode == 20 and "CONTAINMENT FAILED" in r_v_utf8_stop.stderr and v_stop_log.exists(),
      "malformed UTF-8 on failed docker stop exits 20 (CONTAINMENT FAILED) instead of crashing with rc=1",
      (r_v_utf8_stop.returncode, r_v_utf8_stop.stderr))
v_stop_log.unlink()
# Malformed UTF-8 emitted by post-stop docker inspect -> must exit 20 (CONTAINMENT FAILED).
v_mode_file.write_text("bad_utf8_post_inspect")
r_v_utf8_post = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                               capture_output=True, text=True, env=v_env)
check(r_v_utf8_post.returncode == 20 and "CONTAINMENT FAILED" in r_v_utf8_post.stderr and v_stop_log.exists(),
      "malformed UTF-8 on post-stop docker inspect exits 20 (CONTAINMENT FAILED)",
      (r_v_utf8_post.returncode, r_v_utf8_post.stderr))
v_stop_log.unlink()
# Ambiguous multi-line stderr containing 'no such object' + daemon error -> must exit 20 (CONTAINMENT FAILED), never 10.
v_mode_file.write_text("ambiguous_absent_post_inspect")
r_v_ambig = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                           capture_output=True, text=True, env=v_env)
check(r_v_ambig.returncode == 20 and "CONTAINMENT FAILED" in r_v_ambig.stderr and v_stop_log.exists(),
      "ambiguous post-stop inspect stderr with secondary daemon error exits 20 (CONTAINMENT FAILED)",
      (r_v_ambig.returncode, r_v_ambig.stderr))
v_stop_log.unlink()
# Post-stop inspect still reports running=true -> must exit 20 and report CONTAINMENT FAILED.
v_mode_file.write_text("stop_still_running")
r_v_still = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                           capture_output=True, text=True, env=v_env)
check(r_v_still.returncode == 20 and "CONTAINMENT FAILED" in r_v_still.stderr and v_stop_log.exists(),
      "post-stop inspect reporting running=true exits 20 and reports CONTAINMENT FAILED",
      (r_v_still.returncode, r_v_still.stderr))
v_stop_log.unlink()
# docker inspect timeout -> caught and attempts docker stop hermes fail-closed.
v_code_timeout = verify_ro_code.replace("timeout=30", "timeout=0.5")
assert v_code_timeout != verify_ro_code
v_mode_file.write_text("inspect_timeout")
r_v_to = subprocess.run([sys.executable, "-I", "-c", v_code_timeout, str(v_home), "true", str(v_proc)],
                        capture_output=True, text=True, env=v_env)
check(r_v_to.returncode == 10 and "TimeoutExpired" in r_v_to.stderr and v_stop_log.exists(),
      "docker inspect timeout triggers stop cleanup and exits 10 (contained)",
      (r_v_to.returncode, r_v_to.stderr, v_stop_log.exists()))
v_stop_log.unlink()
# Invalid UTF-8 in mountinfo -> caught by containment boundary and stops hermes fail-closed.
v_mode_file.write_text("ok")
(v_pid / "mountinfo").write_bytes(b"\xff\xfe\x00\x01")
r_v_utf8 = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                          capture_output=True, text=True, env=v_env)
check(r_v_utf8.returncode == 10 and "UnicodeDecodeError" in r_v_utf8.stderr and
      "container stopped and confirmed" in r_v_utf8.stderr and v_stop_log.exists(),
      "invalid UTF-8 in mountinfo triggers stop cleanup and confirms containment (rc=10)",
      (r_v_utf8.returncode, r_v_utf8.stderr, v_stop_log.exists()))
v_stop_log.unlink()
(v_pid / "mountinfo").write_text("\n".join(
    f"100 1 8:1 / /opt/hermes-ro/{name} ro,relatime - ext4 /dev/sda1 rw" for _, name in ro_map
) + "\n")
# require_running=false (compose up failed before starting hermes): exits 0 cleanly when hermes is not running
# or absent, while still failing closed + stopping if hermes IS running with mismatched mounts; require_running=true
# on absent fails closed.
v_mode_file.write_text("not_running")
r_v_notrun = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "false", str(v_proc)],
                            capture_output=True, text=True, env=v_env)
v_mode_file.write_text("absent")
r_v_abs_false = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "false", str(v_proc)],
                               capture_output=True, text=True, env=v_env)
r_v_abs_true = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "true", str(v_proc)],
                              capture_output=True, text=True, env=v_env)
v_stop_log.unlink()
v_mode_file.write_text("ok")
r_v_failed_up_running = subprocess.run([sys.executable, "-I", str(verify_ro_script), str(v_home), "false", str(v_proc)],
                                       capture_output=True, text=True, env=v_env)
check(r_v_notrun.returncode == 0 and r_v_abs_false.returncode == 0 and r_v_abs_true.returncode == 10 and
      r_v_failed_up_running.returncode == 10 and v_stop_log.exists(),
      "require_running=false allows absent/stopped hermes after failed compose up while stopping a running tampered hermes, and require_running=true refuses absent",
      (r_v_notrun.returncode, r_v_abs_false.returncode, r_v_abs_true.returncode, r_v_failed_up_running.returncode))
v_stop_log.unlink()
# Writable mountinfo regression: mountinfo reports rw instead of ro
(v_pid / "mountinfo").write_text("\n".join(
    f"100 1 8:1 / /opt/hermes-ro/{name} {'rw' if name == 'repos' else 'ro'},relatime - ext4 /dev/sda1 rw"
    for _, name in ro_map
) + "\n")
r_v_rw = subprocess.run([sys.executable, "-I", "-c", v_code_same, str(v_home), "true", str(v_proc)],
                        capture_output=True, text=True, env=v_env)
check(r_v_rw.returncode == 10 and "not mounted read-only" in r_v_rw.stderr and v_stop_log.exists(),
      "post-compose mount verification stops hermes and fails closed if any /opt/hermes-ro/* mount is not read-only",
      (r_v_rw.returncode, r_v_rw.stderr))
# Verify vps-apply.py restart_app("hermes") & verify_hermes_ro_mounts() across success, Compose failure,
# UnicodeDecodeError on Compose output, rc=10 vs rc=20 vs generic crash rc=1 containment reporting, and >=120s timeout.
import io as _io, contextlib as _ctxlib
apply_calls = []
orig_apply_rt = apply_.runtime
orig_apply_sub = apply_.subprocess.run
orig_apply_verify = apply_.verify_hermes_ro_mounts
orig_apply_home = apply_.app_home
try:
    apply_.runtime = lambda: "docker"
    apply_.app_home = lambda app: v_home
    # 1. restart_app invokes verify_hermes_ro_mounts on ok, verifier-fail, compose-rc=1, AND UnicodeDecodeError.
    apply_.subprocess.run = lambda argv, **kw: subprocess.CompletedProcess(argv, 0, "", "")
    apply_.verify_hermes_ro_mounts = lambda require_running=True: (apply_calls.append(("ok", require_running)) or True)
    r_ok_app = apply_.restart_app("hermes")
    apply_.verify_hermes_ro_mounts = lambda require_running=True: (apply_calls.append(("fail_v", require_running)) or False)
    r_bad_v = apply_.restart_app("hermes")
    apply_.subprocess.run = lambda argv, **kw: subprocess.CompletedProcess(argv, 1, "", "boom")
    apply_.verify_hermes_ro_mounts = lambda require_running=True: (apply_calls.append(("fail_up", require_running)) or True)
    r_bad_up = apply_.restart_app("hermes")
    def _raise_ude(argv, **kw):
        raise UnicodeDecodeError("utf-8", b"\xff", 0, 1, "bad byte")
    apply_.subprocess.run = _raise_ude
    apply_.verify_hermes_ro_mounts = lambda require_running=True: (apply_calls.append(("ude", require_running)) or True)
    r_ude = apply_.restart_app("hermes")
    # 2. Real verify_hermes_ro_mounts enforces timeout >= 120 and distinguishes rc=10 (contained) vs rc=20/rc=1/OSError.
    apply_.verify_hermes_ro_mounts = orig_apply_verify
    seen_timeouts = []
    def _mk_ver(rc):
        def _run(argv, **kw):
            seen_timeouts.append(kw.get("timeout"))
            return subprocess.CompletedProcess(argv, rc, "", "")
        return _run
    buf10, buf20, buf1, buf_os = _io.StringIO(), _io.StringIO(), _io.StringIO(), _io.StringIO()
    apply_.subprocess.run = _mk_ver(10)
    with _ctxlib.redirect_stderr(buf10):
        v10 = apply_.verify_hermes_ro_mounts(True)
    apply_.subprocess.run = _mk_ver(20)
    with _ctxlib.redirect_stderr(buf20):
        v20 = apply_.verify_hermes_ro_mounts(True)
    apply_.subprocess.run = _mk_ver(1)
    with _ctxlib.redirect_stderr(buf1):
        v1 = apply_.verify_hermes_ro_mounts(True)
    def _raise_os(argv, **kw):
        seen_timeouts.append(kw.get("timeout"))
        raise OSError("missing binary")
    apply_.subprocess.run = _raise_os
    with _ctxlib.redirect_stderr(buf_os):
        v_os = apply_.verify_hermes_ro_mounts(True)
finally:
    apply_.runtime = orig_apply_rt
    apply_.subprocess.run = orig_apply_sub
    apply_.verify_hermes_ro_mounts = orig_apply_verify
    apply_.app_home = orig_apply_home
check(r_ok_app is not None and r_ok_app.returncode == 0 and r_bad_v is None and
      r_bad_up is not None and r_bad_up.returncode == 1 and r_ude is None and
      apply_calls == [("ok", True), ("fail_v", True), ("fail_up", False), ("ude", False)] and
      all(isinstance(to, int) and to >= 120 for to in seen_timeouts) and
      v10 is False and "container stopped and confirmed" in buf10.getvalue() and
      v20 is False and "CONTAINMENT FAILED" in buf20.getvalue() and
      v1 is False and "CONTAINMENT FAILED" in buf1.getvalue() and
      v_os is False and "CONTAINMENT FAILED" in buf_os.getvalue(),
      "vps-apply restart_app('hermes') verifies on success/failure/UnicodeDecodeError with >=120s timeout and treats only rc=10 as confirmed containment (rc=1/rc=20/error -> CONTAINMENT FAILED)",
      (apply_calls, seen_timeouts, buf10.getvalue(), buf20.getvalue(), buf1.getvalue(), buf_os.getvalue()))
# Verify vps-backup.py verify_hermes_ro_mounts() behaviorally (>=120s timeout, rc=10 vs rc=20/rc=1/error) and to_docker() hook.
bak_mod = load("vps_backup_ro_test", role / "files/vps-backup.py")
bak_timeouts = []
orig_bak_home = bak_mod.home
orig_bak_sub = bak_mod.subprocess.run
try:
    bak_mod.home = lambda app: v_home
    def _mk_bak(rc):
        def _run(argv, **kw):
            bak_timeouts.append(kw.get("timeout"))
            return subprocess.CompletedProcess(argv, rc, b"", b"")
        return _run
    bak_mod.subprocess.run = _mk_bak(0)
    bak_mod.verify_hermes_ro_mounts(True)
    bak_mod.subprocess.run = _mk_bak(10)
    try:
        bak_mod.verify_hermes_ro_mounts(True)
        bak_rc10 = ""
    except bak_mod.Fail as exc:
        bak_rc10 = str(exc)
    bak_mod.subprocess.run = _mk_bak(20)
    try:
        bak_mod.verify_hermes_ro_mounts(True)
        bak_rc20 = ""
    except bak_mod.Fail as exc:
        bak_rc20 = str(exc)
    bak_mod.subprocess.run = _mk_bak(1)
    try:
        bak_mod.verify_hermes_ro_mounts(True)
        bak_rc1 = ""
    except bak_mod.Fail as exc:
        bak_rc1 = str(exc)
    def _bak_err(argv, **kw):
        bak_timeouts.append(kw.get("timeout"))
        raise OSError("boom")
    bak_mod.subprocess.run = _bak_err
    try:
        bak_mod.verify_hermes_ro_mounts(True)
        bak_err_msg = ""
    except bak_mod.Fail as exc:
        bak_err_msg = str(exc)
    def _bak_no_user(app):
        raise KeyError(app)
    bak_mod.home = _bak_no_user
    try:
        bak_mod.verify_hermes_ro_mounts(True)
        bak_key_msg = ""
    except bak_mod.Fail as exc:
        bak_key_msg = str(exc)
finally:
    bak_mod.home = orig_bak_home
    bak_mod.subprocess.run = orig_bak_sub
backup_src = (role / "files/vps-backup.py").read_text()
check(all(isinstance(to, int) and to >= 120 for to in bak_timeouts) and
      bak_rc10 == "hermes ro-mounts (container stopped)" and
      bak_rc20 == "hermes ro-mounts CONTAINMENT FAILED" and
      bak_rc1 == "hermes ro-mounts CONTAINMENT FAILED" and
      bak_err_msg == "hermes ro-mounts CONTAINMENT FAILED" and
      bak_key_msg == "hermes ro-mounts CONTAINMENT FAILED" and
      "verify_hermes_ro_mounts(require_running=False)" in backup_src and
      "verify_hermes_ro_mounts(require_running=True)" in backup_src,
      "vps-backup verify_hermes_ro_mounts uses >=120s timeout, treats only rc=10 as confirmed containment (rc=1/rc=20/KeyError/error -> CONTAINMENT FAILED), and hooks both success and failure in to_docker()",
      (bak_timeouts, bak_rc10, bak_rc20, bak_rc1, bak_err_msg, bak_key_msg))

task = tasks[names.index("Hold every Hermes profile in the bubblewrap sandbox")]
nb = tasks[names.index("Build Hermes's profiles, skills and plugins from git with Hermes's own commands")]
restart = tasks[names.index("Restart Hermes's gateway after a profile, plugin or sandbox changed")]
argv = task["ansible.builtin.command"]["argv"]
check(argv[:3] == ["python3", "-I", "-c"] and argv[4].endswith("/data") and argv[5:] == [
          "{{ vps_app_host_hermes_sandbox_cwd }}", "{{ vps_app_host_hermes_workspace_profiles | to_json }}",
          "{{ vps_app_host_hermes_readonly_profiles | to_json }}", "{{ vps_app_host_hermes_readonly_binds | to_json }}",
          "{{ vps_app_host_hermes_shared_readonly_binds | to_json }}", "{{ vps_app_host_hermes_bubblewrap_ref }}",
          "{{ vps_app_host_hermes_sandbox_memory_mb }}",
          "{{ vps_app_host_hermes_network_profiles | to_json }}"],
      "the sandbox task runs its own code with the role's bind lists, the bubblewrap pin, memory_mb and the network profile list", argv[5:])
check(names.index("Restart Hermes after enabling gateway Webapp") < names.index(nb["name"]) < names.index(task["name"])
      < names.index(restart["name"]) < names.index("Every container runs and every proof passes") and
      nb["ansible.builtin.command"]["argv"][2] == "/usr/local/sbin/hermes-native-build" and
      len(nb["ansible.builtin.command"]["argv"]) == 6 and
      "hermes-qdrant.env" in nb["ansible.builtin.command"]["argv"][5] and
      "/.config/vps-apps/qdrant.env" in nb["ansible.builtin.command"]["argv"][5] and
      "HERMES_QDRANT_SECRETS_FILE={{ vps_app_host_sops_tmpfs_dir }}/hermes-qdrant.env"
      in (role / "tasks/docker.yml").read_text(),
      "the native build receives the host-side qdrant.env path, then the sandbox task and one gateway restart run before proofs")
code = argv[3]
check("symlink(" not in code and "../../../plugins/bubblewrap" not in code, "the sandbox task makes no plugin symlink")
check(defaults["vps_app_host_hermes_sandbox_cwd"] == CWD and defaults["vps_app_host_hermes_sandbox_memory_mb"] == 2048 and
      defaults["vps_app_host_hermes_workspace_profiles"] == ["builder"]
      and defaults["vps_app_host_hermes_readonly_profiles"] == ["default", "architect", "verifier", "ops", "researcher", "curator"] and
      defaults["vps_app_host_hermes_network_profiles"] == ["ops", "researcher"] and
      defaults["vps_app_host_hermes_shared_readonly_binds"] == [NB, GO] and
      "hermes-pack.yaml" in defaults["vps_app_host_hermes_bubblewrap_ref"],
      "defaults: builder writes the workspace and keeps network only on ops/researcher; default/architect/verifier/ops/researcher/curator read; everyone reads agent-notebook and graphify-out")
BW = refs["bubblewrap"]["ref"]
data, log, bin_ = t / "data", t / "docker.log", t / "bin"
bin_.mkdir()
(bin_ / "docker").write_text(f"""#!{sys.executable}
import json, os, sys
from pathlib import Path
import yaml
data, log = Path({str(data)!r}), Path({str(log)!r})
a = sys.argv[1:]
with log.open("a") as f:
    f.write(json.dumps(a) + "\\n")
if a[:2] == ["exec", "hermes"]:
    sys.exit(0)
assert a[:4] == ["exec", "-u", "hermes", "hermes"], a
a = a[4:]
if a[:2] == ["rm", "-f"]:
    os.unlink(str(data) + a[2][len("/opt/data"):])
    sys.exit(0)
assert a[0] == "hermes", a
a = a[1:]
home = data
if a[:1] == ["-p"]:
    home, a = data / "profiles" / a[1], a[2:]
cfg = home / "config.yaml"
doc = yaml.safe_load(cfg.read_text()) or {{}}
if a[:2] == ["config", "set"]:
    node = doc
    *path, last = a[2].split(".")
    for k in path:
        node = node.setdefault(k, {{}})
    node[last] = a[3] if a[2] == "memory.provider" else yaml.safe_load(a[3])
elif a[:3] == ["plugins", "enable", "bubblewrap"]:
    doc.setdefault("plugins", {{}}).setdefault("enabled", []).append("bubblewrap")
elif a[:3] == ["plugins", "install", "bubblewrap"]:
    assert a[3:] == ["--ref", {BW!r}, "--enable", "--yes-deps"], a
    (home / "plugins/bubblewrap").mkdir(parents=True, exist_ok=True)
    doc.setdefault("plugins", {{}}).setdefault("enabled", []).append("bubblewrap")
else:
    sys.exit(f"unexpected: {{a}}")
cfg.write_text(yaml.safe_dump(doc, sort_keys=False))
""")
(bin_ / "docker").chmod(0o755)
env = {**os.environ, "PATH": f"{bin_}:{os.environ.get('PATH', '')}"}
RO = defaults["vps_app_host_hermes_readonly_binds"]
def run(workspace=("builder",), readonly=("default", "verifier"), artifacts=RO, shared=(NB, GO), path=None,
        memory_mb="2048", network=("ops", "researcher")):
    log.write_text("")
    net_arg = network if isinstance(network, str) else json.dumps(list(network))
    r = subprocess.run([sys.executable, "-I", "-c", code, str(path or data), CWD, json.dumps(list(workspace)),
                        json.dumps(list(readonly)), json.dumps(list(artifacts)), json.dumps(list(shared)), BW, memory_mb, net_arg],
                       capture_output=True, text=True, env=env)
    return r, [json.loads(x) for x in log.read_text().splitlines()] if log.exists() else []

(data / "plugins/bubblewrap").mkdir(parents=True)
(data / "config.yaml").write_text("model:\n  default: m\nplugins:\n  enabled:\n  - google\n  entries:\n    bubblewrap:\n"
                                  "      settings:\n        binds:\n        - {src: /opt/data/kanban/workspaces, readonly: false}\n"
                                  "        - {src: /opt/data/knowledge/agent-notebook, readonly: true}\n"
                                  "        - {src: /opt/data/kanban/attachments, readonly: true}\n"
                                  "        - {src: /opt/data/workspace, readonly: false}\n")
for p in ("builder", "verifier", "researcher", "forged"):
    (data / "profiles" / p).mkdir(parents=True)
    (data / "profiles" / p / "config.yaml").write_text("model:\n  default: m\n")
(data / "profiles/bench-mem-empty").mkdir()
ops = data / "profiles/ops"
(ops / "plugins").mkdir(parents=True)
(ops / "plugins/bubblewrap").symlink_to("../../../plugins/bubblewrap")
(ops / "config.yaml").write_text("terminal:\n  backend: bubblewrap\n  cwd: /var/tmp/hermes-sandbox-work\n")

before = apply_.hermes_sandbox_proof(data)
check(before.startswith("FAIL (0/7 profiles;") and "bench-mem-empty: no config" in before and "/var/tmp" not in before,
      "the proof fails before the task, naming each profile, never a value", before)
r, calls = run()
check(r.returncode == 0, "the task runs", r.stderr)
check(["exec", "hermes", "install", "-d", "-o", "hermes", "-g", "hermes", "-m", "0755", CWD] in calls and
      not (data / "profiles/bench-mem-empty").exists(), "the cwd is made 0755 (as the host folder) and an empty profile goes")
check(not (ops / "plugins/bubblewrap").is_symlink() and (ops / "plugins/bubblewrap").is_dir() and
      ["exec", "-u", "hermes", "hermes", "rm", "-f", "/opt/data/profiles/ops/plugins/bubblewrap"] in calls and
      not any(os.path.islink(p) for p in data.rglob("*")),
      "an old plugin symlink is removed and bubblewrap installed natively at its pin; no symlink is left")
docs = {p: yaml.safe_load((data / ("profiles/" + p if p != "default" else "") / "config.yaml").read_text())
        for p in ("default", "builder", "verifier", "ops", "researcher", "forged")}
for p, doc in docs.items():
    bw = doc["plugins"]["entries"]["bubblewrap"]
    check(doc["terminal"] == {"backend": "bubblewrap", "cwd": CWD} and bw["settings"]["home_default_deny"] == "all" and
          bw["settings"].get("memory_mb") == 2048 and bw["enabled"] is True,
          f"{p}: bubblewrap, the shared cwd, deny-all, memory_mb 2048, and the plugin on", doc)
check({p: d["plugins"]["entries"]["bubblewrap"]["settings"].get("profile") for p, d in docs.items()} ==
      {"default": "restricted", "builder": "workspace", "verifier": "restricted", "ops": "network",
       "researcher": "network", "forged": "restricted"},
      "the task converges each profile's bubblewrap isolation profile: restricted, workspace or network",
      {p: d["plugins"]["entries"]["bubblewrap"]["settings"].get("profile") for p, d in docs.items()})
st = {p: d["plugins"]["entries"]["bubblewrap"]["settings"] for p, d in docs.items()}
check(st["default"]["binds"][0] == {"src": "/opt/data/kanban/workspaces", "readonly": False} and
      st["default"]["binds"][1:] == binds["default"], "default: its unmanaged bind is kept, the workspace bind goes, "
      "and the managed binds equal its distribution's", st["default"]["binds"])
for p in ("builder", "verifier"):
    check(st[p]["binds"] == binds[p] and st[p].get("home_allow", []) == dist[p]["plugins"]["entries"]["bubblewrap"]["settings"]["home_allow"],
          f"{p}: the task's binds and home_allow equal its distribution's", st[p])
check(st["ops"]["binds"] == [{"src": NB, "readonly": True}, {"src": GO, "readonly": True}] and not st["ops"].get("home_allow"),
      "a profile outside both lists reads only agent-notebook and graphify-out", st["ops"])
proof = apply_.hermes_sandbox_proof(data)
check(proof == "pass (6/6 profiles: terminal.backend bubblewrap, home_default_deny all, profile parity)",
      "the proof passes after the task", proof)
r2, calls2 = run()
check(r2.returncode == 0 and "changed" not in r2.stdout and all(c[:2] == ["exec", "hermes"] for c in calls2),
      "a second run changes nothing", (r2.stdout, calls2))
# Drift: verifier drifted to network, builder lost its profile -> the task repairs both and is quiet afterwards.
v_doc = yaml.safe_load((data / "profiles/verifier/config.yaml").read_text())
v_doc["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] = "network"
(data / "profiles/verifier/config.yaml").write_text(yaml.safe_dump(v_doc))
b_doc = yaml.safe_load((data / "profiles/builder/config.yaml").read_text())
del b_doc["plugins"]["entries"]["bubblewrap"]["settings"]["profile"]
(data / "profiles/builder/config.yaml").write_text(yaml.safe_dump(b_doc))
r_dr, calls_dr = run()
check(r_dr.returncode == 0 and
      yaml.safe_load((data / "profiles/verifier/config.yaml").read_text())["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] == "restricted" and
      yaml.safe_load((data / "profiles/builder/config.yaml").read_text())["plugins"]["entries"]["bubblewrap"]["settings"]["profile"] == "workspace" and
      any(c[-2:] == ["plugins.entries.bubblewrap.settings.profile", "restricted"] for c in calls_dr) and
      any(c[-2:] == ["plugins.entries.bubblewrap.settings.profile", "workspace"] for c in calls_dr),
      "the task repairs a drifted bubblewrap profile (network -> restricted) and a missing profile (builder -> workspace)",
      (r_dr.stdout, r_dr.stderr))
r_dr2, _ = run()
check(r_dr2.returncode == 0 and "changed" not in r_dr2.stdout, "and the next run is quiet again", r_dr2.stdout)
r, _ = run(workspace=("builder", "verifier"))
check(r.returncode != 0 and "both a workspace writer and a read-only reader: verifier" in r.stderr,
      "a profile in both lists is refused", r.stderr)
r, _ = run(artifacts=["/opt/hermes-ro/repos", "/opt/hermes-ro/repos/x"])
check(r.returncode != 0 and "must not nest" in r.stderr, "nested read-only binds are refused", r.stderr)
r, _ = run(artifacts=["/opt/data/knowledge/agent-notebook"])
check(r.returncode != 0 and "must sit outside /opt/data" in r.stderr,
      "a read-only bind under /opt/data is refused (bubblewrap is_sensitive_source regression guard)", r.stderr)
r, _ = run(shared=["/opt/data/knowledge/agent-notebook"])
check(r.returncode != 0 and "must sit outside /opt/data" in r.stderr,
      "a shared read-only bind under /opt/data is refused", r.stderr)
r, _ = run(shared=["/opt/data/workspace/notes"])
check(r.returncode != 0 and "workspace root or under it" in r.stderr, "a shared bind under the workspace is refused", r.stderr)
r, _ = run(network=("default", "ops"))
check(r.returncode != 0 and "default profile must not be a network profile" in r.stderr,
      "the default profile is refused as a network profile", r.stderr)
r, _ = run(workspace=("builder",), network=("builder", "ops"))
check(r.returncode != 0 and "both a workspace writer and a network profile: builder" in r.stderr,
      "a profile in both the workspace and network lists is refused", r.stderr)
for bad_net in ("ops", [], '{"ops": true}', "[1]"):
    r, _ = run(network=bad_net)
    check(r.returncode != 0 and "network profiles must be a list of profile names" in r.stderr,
          f"a non-list or empty network profile input is refused ({bad_net!r})", r.stderr)
vcfg = data / "profiles/verifier/config.yaml"
good = vcfg.read_text()
doc = yaml.safe_load(good)
doc["plugins"]["entries"]["bubblewrap"]["settings"]["binds"] += [{"src": "/opt/data//workspace", "readonly": False},
                                                                 {"src": "/opt/data/workspace/repos/../", "readonly": False}]
doc["plugins"]["entries"]["bubblewrap"]["settings"]["home_allow"] = ["workspace"]
vcfg.write_text(yaml.safe_dump(doc))
r, _ = run()
st_v = yaml.safe_load(vcfg.read_text())["plugins"]["entries"]["bubblewrap"]["settings"]
check(r.returncode == 0 and st_v["binds"] == binds["verifier"] and st_v["home_allow"] == [],
      "a read-write workspace bind smuggled into verifier (doubled slash, ..) is taken away", st_v)
mm = yaml.safe_load(vcfg.read_text())
mm["plugins"]["entries"]["bubblewrap"]["settings"]["memory_mb"] = 256
vcfg.write_text(yaml.safe_dump(mm))
r_mb, _ = run()
check(r_mb.returncode == 0 and
      yaml.safe_load(vcfg.read_text())["plugins"]["entries"]["bubblewrap"]["settings"]["memory_mb"] == 2048,
      "a drifted bubblewrap memory_mb is put back to 2048", r_mb.stderr)
vcfg.write_text(good)
for bad_mb in ("0", "256", "4096", "-1", "2048.5", "big", ""):
    r_bad, _ = run(memory_mb=bad_mb)
    check(r_bad.returncode != 0 and "memory_mb" in r_bad.stderr,
          f"the sandbox task fails closed on memory_mb {bad_mb!r}", r_bad.stderr)
bad_mem = yaml.safe_load(good)
bad_mem.setdefault("memory", {})["provider"] = "mem0"
vcfg.write_text(yaml.safe_dump(bad_mem))
check(apply_.hermes_sandbox_proof(data) == "pass (6/6 profiles: terminal.backend bubblewrap, home_default_deny all, profile parity)",
      "a non-empty memory.provider passes the proof during a reviewed memory experiment",
      apply_.hermes_sandbox_proof(data))
run()
check(yaml.safe_load(vcfg.read_text())["memory"]["provider"] == "mem0",
      "the sandbox task preserves declared memory.provider (hermes-native-build owns memory.provider convergence)")
vcfg.write_text(good)
bad_home = yaml.safe_load(good)
bad_home["plugins"]["entries"]["bubblewrap"]["settings"]["home_default_deny"] = "none"
vcfg.write_text(yaml.safe_dump(bad_home))
check(apply_.hermes_sandbox_proof(data) == "FAIL (5/6 profiles; verifier: home_default_deny)",
      "a broken home_default_deny fails the proof", apply_.hermes_sandbox_proof(data))
bad_bw = yaml.safe_load(good)
bad_bw["terminal"]["backend"] = "local"
vcfg.write_text(yaml.safe_dump(bad_bw))
check(apply_.hermes_sandbox_proof(data) == "FAIL (5/6 profiles; verifier: backend)",
      "a broken bubblewrap backend fails the proof", apply_.hermes_sandbox_proof(data))
vcfg.write_text(good)
(ops / "plugins/bubblewrap").rmdir()
(ops / "plugins/bubblewrap").symlink_to("../../../plugins/bubblewrap")
check(apply_.hermes_sandbox_proof(data) == "FAIL (5/6 profiles; ops: plugin)", "a plugin symlink fails the proof")
(ops / "plugins/bubblewrap").unlink()
(ops / "plugins/bubblewrap").mkdir()
# The proof fails closed on any bubblewrap isolation profile drift, naming the profile and never the value.
def set_sandbox_profile(p, value):
    home = data if p == "default" else data / "profiles" / p
    cfgp = home / "config.yaml"
    doc = yaml.safe_load(cfgp.read_text())
    s = doc["plugins"]["entries"]["bubblewrap"]["settings"]
    if value is None:
        s.pop("profile", None)
    else:
        s["profile"] = value
    cfgp.write_text(yaml.safe_dump(doc))
PROFILE_OK = {"default": "restricted", "builder": "workspace", "verifier": "restricted", "ops": "network",
              "researcher": "network", "forged": "restricted"}
for p, val in (("default", "network"), ("verifier", "network"), ("forged", "network"), ("builder", "network"),
               ("default", None), ("verifier", None), ("forged", None), ("builder", None),
               ("verifier", "workspace"), ("builder", "restricted"),
               ("ops", "restricted"), ("researcher", "restricted"), ("ops", None), ("researcher", None)):
    set_sandbox_profile(p, val)
    got = apply_.hermes_sandbox_proof(data)
    check(got == f"FAIL (5/6 profiles; {p}: profile)",
          f"the proof fails closed when {p}'s bubblewrap profile is {val or 'missing'}", got)
    set_sandbox_profile(p, PROFILE_OK[p])
check(apply_.hermes_sandbox_proof(data) == "pass (6/6 profiles: terminal.backend bubblewrap, home_default_deny all, profile parity)",
      "every profile's isolation profile holds again", apply_.hermes_sandbox_proof(data))

# Nothing is followed through a symlink.
outside = t / "outside"
(outside / "plugins").mkdir(parents=True)
(outside / "config.yaml").write_text("model:\n  default: m\n")
(data / "profiles/evil").symlink_to(outside)
r, calls = run()
check(r.returncode != 0 and "evil is a symlink" in r.stderr and not any("evil" in json.dumps(c) for c in calls) and
      (outside / "config.yaml").read_text() == "model:\n  default: m\n", "a symlinked profile folder stops the task", r.stderr)
check(apply_.hermes_sandbox_proof(data) == "FAIL (6/7 profiles; evil: symlink)", "and fails the proof")
(data / "profiles/evil").unlink()
bp = data / "profiles/builder"
(bp / "plugins").rename(t / "builder-plugins")
(bp / "plugins").symlink_to(outside / "plugins")
r, _ = run()
check(r.returncode != 0 and "builder plugins folder is a symlink" in r.stderr and not any((outside / "plugins").iterdir()),
      "a symlinked plugins folder stops the task, installing nothing through it", r.stderr)
(bp / "plugins").unlink()
(t / "builder-plugins").rename(bp / "plugins")
bc = bp / "config.yaml"
bc.rename(outside / "b.yaml")
bc.symlink_to(outside / "b.yaml")
r, calls = run()
check(r.returncode != 0 and "builder config.yaml is a symlink" in r.stderr and
      not any(c[5:7] == ["-p", "builder"] for c in calls), "a symlinked config.yaml stops the task", r.stderr)
check(apply_.hermes_sandbox_proof(data) == "FAIL (5/6 profiles; builder: config symlink)", "and fails the proof")
bc.unlink()
(outside / "b.yaml").rename(bc)
pdef = data / "profiles/default"
pdef.mkdir()
(pdef / "config.yaml").write_text("x: 1\n")
r, _ = run()
check(r.returncode != 0 and "collides with the root profile" in r.stderr, "a named profiles/default folder is refused")
(pdef / "config.yaml").unlink()
pdef.rmdir()
inj = data / "profiles" / "evil\nvps-apply: hermes sandbox proof: pass"
inj.mkdir()
got = apply_.hermes_sandbox_proof(data)
check("\n" not in got and got.startswith("FAIL (6/7 profiles; "), "a newline in a profile name cannot inject a line", got)
inj.rmdir()
link_data = t / "data-link"
link_data.symlink_to(data)
check(apply_.hermes_sandbox_proof(link_data).startswith("FAIL (no data folder"), "a symlinked data folder fails the proof")
r, _ = run(path=link_data)
check(r.returncode != 0 and "refusing to follow" in r.stderr, "and stops the task", r.stderr)
check(apply_.hermes_sandbox_proof(data).startswith("pass (6/6"), "every profile holds again", apply_.hermes_sandbox_proof(data))

# Native Hermes profile delete tombstones live under profiles/.deleted/; both sandbox task and proof skip it,
# while still refusing a symlinked .deleted entry.
deldir = data / "profiles/.deleted"
deldir.mkdir()
(deldir / "retired-probe").write_text("deleted\n")
r, _ = run()
check(r.returncode == 0, "the sandbox task skips native profiles/.deleted tombstones", r.stderr)
check(apply_.hermes_sandbox_proof(data).startswith("pass (6/6"), "the proof skips native profiles/.deleted tombstones", apply_.hermes_sandbox_proof(data))
(deldir / "retired-probe").unlink()
deldir.rmdir()
deldir.symlink_to(t)
r, _ = run()
check(r.returncode != 0 and "symlink" in r.stderr, "a symlinked profiles/.deleted is still refused by the sandbox task", r.stderr)
check(".deleted: symlink" in apply_.hermes_sandbox_proof(data), "and fails the proof", apply_.hermes_sandbox_proof(data))
deldir.unlink()

# (d) Under Docker, vps-backup proofs needs `hermes sandbox proof: pass`, read from vps-apply status.
backup.runtime, backup.manifest_local_state, backup.say = (lambda: "docker"), (lambda: "bootstrap"), (lambda msg: None)
backup.manifest_expected = lambda lines=None: False
backup.CADDY_ENV = t / "no-caddy.env"
names_ = ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "paperclip-db", "paperclip")
def backup_proofs():
    status = "".join(f"vps-apply: {n} proof: pass (stand-in)\n" for n in names_)
    status += f"vps-apply: hermes sandbox proof: {apply_.hermes_sandbox_proof(data)}\n"
    backup.run = lambda argv, label, **kw: status
    try:
        backup.proofs(0)
        return None
    except backup.Fail as e:
        return str(e)
check(backup.required_proofs() == ["valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db", "paperclip"],
      "under Docker, vps-backup requires the hermes-qdrant and hermes sandbox proofs", backup.required_proofs())
check(backup_proofs() is None, "vps-backup proofs passes when the sandbox proof passes")
bc.write_text(bc.read_text().replace("backend: bubblewrap", "backend: local"))
check(backup_proofs() == "proofs: no pass for hermes sandbox", "and fails when it fails", backup_proofs())
bc.write_text(bc.read_text().replace("backend: local", "backend: bubblewrap"))
set_sandbox_profile("verifier", "network")
check(backup_proofs() == "proofs: no pass for hermes sandbox",
      "and fails when a bubblewrap isolation profile drifts", backup_proofs())
set_sandbox_profile("verifier", "restricted")
backup.runtime = lambda: "podman"
check("hermes sandbox" not in backup.required_proofs(), "under Podman (no sandbox task) it is not required")
sys.exit(fail)
P
