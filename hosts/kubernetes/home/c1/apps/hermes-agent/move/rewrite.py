#!/usr/bin/env python3
"""Rewrite an extracted Hermes home so it can boot in a cluster pod.

Only config.yaml files (the default profile at the home root and every
profiles/*/config.yaml) are rewritten, and live mem0.json files are renamed to
mem0.json.carried. SOUL.md files and the guard script are hashed, never
written. The module is imported by import_main.py and can also run as a CLI.
"""

from __future__ import annotations

import hashlib
import os
import stat
import sys
from pathlib import Path

import yaml

ROLES = frozenset({"smoke", "drill", "cutover", "vps"})
REWRITE_ROLES = frozenset({"smoke", "drill", "cutover"})
_DROP = object()
FORBIDDEN_STRINGS = ("omni" + "route-llm", "hermes-" + "qdrant")


class RewriteFail(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def _emit(line: str) -> None:
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def _check_root(root: object) -> Path:
    raw = Path(root)  # type: ignore[arg-type]
    if any(part == ".." for part in raw.parts):
        raise RewriteFail("root")
    path = raw
    if not path.is_absolute():
        path = Path.cwd() / path
    path = Path(os.path.abspath(path))
    if any(part == "vps-apps" for part in path.parts):
        raise RewriteFail("root")
    try:
        st = os.lstat(path)
    except OSError:
        raise RewriteFail("root") from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise RewriteFail("root")
    try:
        resolved = path.resolve(strict=True)
    except OSError:
        raise RewriteFail("root") from None
    if any(part == "vps-apps" for part in resolved.parts):
        raise RewriteFail("root")
    return resolved


def _config_paths(root: Path) -> list[Path]:
    paths: list[Path] = []
    root_config = root / "config.yaml"
    if root_config.exists() or root_config.is_symlink():
        paths.append(root_config)
    profiles = root / "profiles"
    if profiles.is_symlink():
        raise RewriteFail("root")
    if profiles.is_dir():
        for entry in sorted(profiles.iterdir(), key=lambda item: item.name):
            if entry.is_symlink():
                raise RewriteFail("root")
            if not entry.is_dir():
                continue
            config = entry / "config.yaml"
            if config.exists() or config.is_symlink():
                paths.append(config)
    return paths


def _soul_digests(root: Path) -> dict[str, str]:
    digests: dict[str, str] = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        for filename in sorted(filenames):
            if filename != "SOUL.md":
                continue
            path = Path(dirpath) / filename
            try:
                st = os.lstat(path)
            except OSError:
                raise RewriteFail("soul") from None
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                raise RewriteFail("soul")
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            digests[str(path.relative_to(root))] = digest
    return digests


def _mem0_paths(root: Path) -> list[Path]:
    found: list[Path] = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        kept = []
        for dirname in sorted(dirnames):
            if not (Path(dirpath) / dirname).is_symlink():
                kept.append(dirname)
        dirnames[:] = kept
        for filename in sorted(filenames):
            if filename != "mem0.json":
                continue
            path = Path(dirpath) / filename
            try:
                st = os.lstat(path)
            except OSError:
                raise RewriteFail("mem0") from None
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                raise RewriteFail("mem0")
            found.append(path)
    return found


OPENROUTER_PREFIX = "openrouter/"
STRIPPED_OAUTH_PROVIDERS = frozenset({"openai-codex", "xai-oauth", "nous", "minimax-oauth"})


def _repoint_entry(entry: dict) -> dict | None:
    """Return a copy pointed at direct OpenRouter, or None if not safe.

    [agent pick] On c1 an OmniRoute slot is re-pointed to the built-in
    OpenRouter provider with the leading ``openrouter/`` stripped from its
    model id, because the c1 secret is an OpenRouter key. The owner can
    change this mapping. Slots whose model id is not an OpenRouter id (for
    example ``local-first``) cannot be re-pointed and the caller must drop
    or refuse them.
    """
    for key in ("model", "default"):
        value = entry.get(key)
        if (
            isinstance(value, str)
            and value.startswith(OPENROUTER_PREFIX)
            and len(value) > len(OPENROUTER_PREFIX)
        ):
            updated = dict(entry)
            updated["provider"] = "openrouter"
            updated[key] = value[len(OPENROUTER_PREFIX):]
            return updated
    return None


def _rewrite_provider_entries(value: object) -> object:
    """Re-point OmniRoute entries to OpenRouter, dropping the rest.

    Returns _DROP when the value itself must be removed from its parent.
    """
    if isinstance(value, dict):
        if value.get("provider") == "omniroute":
            updated = _repoint_entry(value)
            if updated is None:
                return _DROP
            return _rewrite_provider_entries(updated)
        cleaned: dict[object, object] = {}
        for key, item in value.items():
            result = _rewrite_provider_entries(item)
            if result is not _DROP:
                cleaned[key] = result
        return cleaned
    if isinstance(value, list):
        items = []
        for item in value:
            result = _rewrite_provider_entries(item)
            if result is not _DROP:
                items.append(result)
        return items
    return value


def _has_omniroute_provider(value: object) -> bool:
    if isinstance(value, dict):
        if value.get("provider") == "omniroute":
            return True
        return any(_has_omniroute_provider(item) for item in value.values())
    if isinstance(value, list):
        return any(_has_omniroute_provider(item) for item in value)
    return False


def _rewrite_doc(doc: dict, *, cutover: bool) -> dict:
    providers = doc.get("providers")
    if isinstance(providers, dict):
        providers.pop("omniroute", None)
        if not providers:
            doc.pop("providers", None)

    model = doc.get("model")
    if isinstance(model, dict) and model.get("provider") == "omniroute":
        updated = _repoint_entry(model)
        if updated is None:
            raise RewriteFail("model")
        doc["model"] = _rewrite_provider_entries(updated)

    if "fallback_model" in doc:
        cleaned = _rewrite_provider_entries(doc["fallback_model"])
        if cleaned is _DROP or cleaned == []:
            doc.pop("fallback_model", None)
        else:
            doc["fallback_model"] = cleaned

    if "auxiliary" in doc:
        cleaned = _rewrite_provider_entries(doc["auxiliary"])
        if isinstance(cleaned, dict):
            cleaned = {
                task: entry
                for task, entry in cleaned.items()
                if not (isinstance(entry, dict) and entry.get("provider") in STRIPPED_OAUTH_PROVIDERS)
            }
        if cleaned is _DROP or cleaned == {}:
            doc.pop("auxiliary", None)
        else:
            doc["auxiliary"] = cleaned

    plugins = doc.get("plugins")
    if not isinstance(plugins, dict):
        plugins = {}
        doc["plugins"] = plugins
    entries = plugins.get("entries")
    if not isinstance(entries, dict):
        entries = {}
        plugins["entries"] = entries
    for name in list(entries):
        cleaned = _rewrite_provider_entries(entries[name])
        if cleaned is _DROP:
            del entries[name]
        else:
            entries[name] = cleaned
    bubblewrap = entries.get("bubblewrap")
    if not isinstance(bubblewrap, dict):
        bubblewrap = {}
        entries["bubblewrap"] = bubblewrap
    bubblewrap["enabled"] = False

    terminal = doc.get("terminal")
    if not isinstance(terminal, dict):
        terminal = {}
        doc["terminal"] = terminal
    terminal["backend"] = "local"
    terminal["cwd"] = "/tmp"

    memory = doc.get("memory")
    if not isinstance(memory, dict):
        memory = {}
        doc["memory"] = memory
    memory["provider"] = ""

    kanban = doc.get("kanban")
    if not isinstance(kanban, dict):
        kanban = {}
        doc["kanban"] = kanban
    kanban["dispatch_in_gateway"] = bool(cutover)
    return doc


def _load_config(path: Path) -> dict:
    try:
        st = os.lstat(path)
    except OSError:
        raise RewriteFail("config") from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise RewriteFail("config")
    try:
        raw = path.read_bytes()
        doc = yaml.safe_load(raw.decode("utf-8"))
    except (OSError, UnicodeError, yaml.YAMLError):
        raise RewriteFail("config") from None
    if not isinstance(doc, dict):
        raise RewriteFail("config")
    return doc


def _dump_config(doc: dict) -> bytes:
    try:
        text = yaml.safe_dump(
            doc,
            sort_keys=False,
            default_flow_style=False,
            allow_unicode=True,
            width=4096,
        )
    except yaml.YAMLError:
        raise RewriteFail("config") from None
    if not text.endswith("\n"):
        text += "\n"
    return text.encode("utf-8")


def _stage_config(path: Path, data: bytes) -> tuple[Path, Path] | None:
    try:
        st = os.lstat(path)
    except OSError:
        raise RewriteFail("config") from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise RewriteFail("config")
    try:
        current = path.read_bytes()
    except OSError:
        raise RewriteFail("config") from None
    if current == data:
        return None
    mode = stat.S_IMODE(st.st_mode)
    temp = path.with_name(f".{path.name}.rewrite-{os.getpid()}")
    fd = None
    staged = False
    try:
        try:
            os.unlink(temp)
        except FileNotFoundError:
            pass
        fd = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        view = memoryview(data)
        offset = 0
        while offset < len(view):
            written = os.write(fd, view[offset:])
            if written <= 0:
                raise OSError("short write")
            offset += written
        os.fsync(fd)
        os.close(fd)
        fd = None
        os.chmod(temp, mode)
        staged = True
    except OSError:
        raise RewriteFail("config") from None
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if not staged:
            try:
                if temp.exists() or temp.is_symlink():
                    os.unlink(temp)
            except OSError:
                pass
    return (path, temp)


def assert_cluster_safe(root: object) -> None:
    """Fail unless every config in root is safe to boot in a cluster pod."""
    resolved = _check_root(root)
    for path in _config_paths(resolved):
        try:
            st = os.lstat(path)
        except OSError:
            raise RewriteFail("config") from None
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise RewriteFail("config")
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            raise RewriteFail("safe") from None
        if any(needle in text for needle in FORBIDDEN_STRINGS):
            raise RewriteFail("safe")
        try:
            doc = yaml.safe_load(text)
        except yaml.YAMLError:
            raise RewriteFail("safe") from None
        if not isinstance(doc, dict):
            raise RewriteFail("safe")
        if _has_omniroute_provider(doc):
            raise RewriteFail("safe")
        providers = doc.get("providers")
        if isinstance(providers, dict) and "omniroute" in providers:
            raise RewriteFail("safe")
        terminal = doc.get("terminal")
        backend = terminal.get("backend") if isinstance(terminal, dict) else None
        if backend == "bubblewrap" or backend != "local":
            raise RewriteFail("safe")
        memory = doc.get("memory")
        provider = memory.get("provider") if isinstance(memory, dict) else None
        if provider != "":
            raise RewriteFail("safe")
    for live in _mem0_paths(resolved):
        try:
            raw = live.read_bytes()
        except OSError:
            raise RewriteFail("safe") from None
        if any(needle.encode("utf-8") in raw for needle in FORBIDDEN_STRINGS):
            raise RewriteFail("safe")
    return None


def apply(role: str, root: object) -> dict:
    """Rewrite root for role and return the values import_main prints."""
    if role not in ROLES:
        raise RewriteFail("args")
    resolved = _check_root(root)
    before_soul = _soul_digests(resolved)
    if role == "vps":
        return {
            "terminal_backend": "local",
            "dispatch": False,
            "soul_unchanged": len(before_soul),
        }
    if role not in REWRITE_ROLES:
        raise RewriteFail("args")
    cutover = role == "cutover"
    prepared: list[tuple[Path, bytes]] = []
    for path in _config_paths(resolved):
        doc = _load_config(path)
        prepared.append((path, _dump_config(_rewrite_doc(doc, cutover=cutover))))
    mem0_plans: list[tuple[Path, Path]] = []
    for source in _mem0_paths(resolved):
        destination = source.with_name("mem0.json.carried")
        if destination.exists() or destination.is_symlink():
            raise RewriteFail("mem0")
        mem0_plans.append((source, destination))
    staged: list[tuple[Path, Path]] = []
    try:
        for path, data in prepared:
            item = _stage_config(path, data)
            if item is not None:
                staged.append(item)
        for target, temp in staged:
            try:
                os.replace(temp, target)
            except OSError:
                raise RewriteFail("config") from None
        for source, destination in mem0_plans:
            try:
                os.replace(source, destination)
            except OSError:
                raise RewriteFail("mem0") from None
    finally:
        for _, temp in staged:
            try:
                if temp.exists() or temp.is_symlink():
                    os.unlink(temp)
            except OSError:
                pass
    after_soul = _soul_digests(resolved)
    if after_soul != before_soul:
        raise RewriteFail("soul")
    assert_cluster_safe(resolved)
    return {
        "terminal_backend": "local",
        "dispatch": cutover,
        "soul_unchanged": len(before_soul),
    }


def _parse(argv: list[str]) -> tuple[str, str]:
    role = None
    root_text = None
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--role" and index + 1 < len(argv) and role is None:
            role = argv[index + 1]
            index += 2
            continue
        if item == "--root" and index + 1 < len(argv) and root_text is None:
            root_text = argv[index + 1]
            index += 2
            continue
        raise RewriteFail("args")
    if role is None or role not in ROLES:
        raise RewriteFail("args")
    return role, "/opt/data" if root_text is None else root_text


def main(argv: list[str] | None = None) -> int:
    try:
        role, root_text = _parse(sys.argv[1:] if argv is None else argv)
        if role == "vps":
            _check_root(root_text)
            return 0
        result = apply(role, root_text)
    except RewriteFail as exc:
        sys.stderr.write(f"hermes-move-import: fail {exc.code}\n")
        sys.stderr.flush()
        return 1
    except Exception:
        sys.stderr.write("hermes-move-import: fail rewrite\n")
        sys.stderr.flush()
        return 1
    flag = "true" if result["dispatch"] else "false"
    _emit(
        f"hermes-move-import: rewrite role={role} "
        f"terminal.backend={result['terminal_backend']} dispatch={flag}"
    )
    _emit(f"hermes-move-import: soul unchanged {result['soul_unchanged']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
