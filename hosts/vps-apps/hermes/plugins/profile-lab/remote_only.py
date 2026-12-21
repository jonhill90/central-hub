"""Remote-only automatic chat routing for Central Hub Hermes profiles.

A local chat model may remain in the OmniRoute catalog so a person can select
it explicitly. Automatic routes — the primary, fallback_model, and the model
OmniRoute uses when the caller does not name one — must not select it. This
module does not call a provider and does not send a request.
"""

from __future__ import annotations

from collections.abc import Callable

REMOTE_OMNIROUTE_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1214"

_LOCAL_MODEL_IDS = frozenset({"local-first", "local-fast", "local-uncensored"})
_LOCAL_PROVIDERS = frozenset({"ollama", "llamacpp", "llama.cpp", "lmstudio", "local"})


class RemoteRoutesExhausted(RuntimeError):
    """Policy result from walk_remote_routes. Not a Hermes turn error.

    The running agent does not raise this. An exhausted chain still ends in
    agent.turn_failure_copy.exhausted_copy, which names the provider and the
    attempt count and says to send /retry. No hook replaces that sentence.
    This message only names the remote routes walk_remote_routes tried and
    states that no local model was contacted.
    """

    def __init__(self, requested: list[tuple[str, str]]) -> None:
        self.requested = tuple(requested)
        if requested:
            named = ", ".join(f"{provider}/{model}" for provider, model in requested)
        else:
            named = "no remote route was configured"
        super().__init__(
            "Remote routes exhausted: "
            + named
            + ". No local model was contacted. "
            "The work is unchanged and recoverable: restore one of the named remote routes, "
            "then resume the same task. "
            "Do not send the turn again until that route is healthy."
        )


def is_local_chat_route(provider: object, model: object) -> bool:
    """True for a local chat backend, including OmniRoute's local-* combos."""
    provider_name = str(provider or "").strip().lower()
    model_name = str(model or "").strip().lower()
    if provider_name in _LOCAL_PROVIDERS:
        return True
    if model_name in _LOCAL_MODEL_IDS:
        return True
    if model_name.startswith("local/") or model_name.startswith("local-"):
        return True
    return False


def route_identity(entry: dict) -> tuple[str, str]:
    """Provider and model from a Hermes route mapping (model or default)."""
    if not isinstance(entry, dict):
        raise TypeError("route entry must be a mapping")
    provider = str(entry.get("provider") or "").strip()
    model = str(entry.get("model") or entry.get("default") or "").strip()
    return provider, model


def drop_local_chat_routes(entries) -> list[dict[str, str]]:
    """Copy of entries with local chat routes and unusable rows removed."""
    kept: list[dict[str, str]] = []
    for entry in entries or []:
        if not isinstance(entry, dict):
            continue
        provider, model = route_identity(entry)
        if not provider or not model or is_local_chat_route(provider, model):
            continue
        kept.append({"provider": provider, "model": model})
    return kept


def walk_remote_routes(entries, fail: Callable[[str, str], bool]) -> dict:
    """Return the first remote route for which fail(provider, model) is false.

    Local chat routes are not passed to fail and are not returned. When every
    remote route fails, raise RemoteRoutesExhausted naming the routes that
    were requested.
    """
    requested: list[tuple[str, str]] = []
    for entry in entries or []:
        if not isinstance(entry, dict):
            continue
        provider, model = route_identity(entry)
        if not provider or not model or is_local_chat_route(provider, model):
            continue
        requested.append((provider, model))
        if fail(provider, model):
            continue
        return {"provider": provider, "model": model, "requested": list(requested)}
    raise RemoteRoutesExhausted(requested)


def implicit_omniroute_model(provider_cfg, requested_model: object = "") -> str:
    """Model OmniRoute would send when the caller leaves the model empty."""
    named = str(requested_model or "").strip()
    if named:
        return named
    if not isinstance(provider_cfg, dict):
        return ""
    return str(provider_cfg.get("default_model") or "").strip()


def _value_mentions_local(value) -> bool:
    if isinstance(value, str):
        return is_local_chat_route("", value) or is_local_chat_route(value, "")
    if isinstance(value, dict):
        for key, item in value.items():
            if isinstance(key, str) and is_local_chat_route("", key):
                return True
            if _value_mentions_local(item):
                return True
        return False
    if isinstance(value, list):
        return any(_value_mentions_local(item) for item in value)
    return False


def remote_alias_selects_local(models) -> list[str]:
    """Remote-looking catalog keys whose value selects a local chat target.

    A key that is itself a local model id is a manual catalog entry, not an alias.
    """
    if not isinstance(models, dict):
        return []
    hits = []
    for key, value in models.items():
        if is_local_chat_route("omniroute", key):
            continue
        if _value_mentions_local(value):
            hits.append(str(key))
    return hits
