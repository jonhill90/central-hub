"""zz-google-ultra-allowance-fallback: flip should_fallback only for Google allowance_limit.

register() wraps the registered google-ai-ultra provider profile's classify_api_error
in-process. If assigning the wrapper does not stick (a proxy or frozen object), it
registers the transform_api_error_classification hook instead, which calls the live
profile method and flips only allowance_limit. No provider is registered, no vendor
file is edited, and no cooldown state is created or changed.

Exit path: delete this plugin directory and its plugin-audiences.yaml row once the
Google plugin sets should_fallback=True for allowance_limit itself.
"""

from __future__ import annotations

from .overlay import wrap_classify

TARGET_PROVIDER = "google-ai-ultra"
_ALLOWANCE_KIND = "allowance_limit"
_HOOKS_REGISTERED: list[int] = []


def _flip(result):
    if not isinstance(result, dict):
        return None
    context = result.get("error_context")
    if not isinstance(context, dict) or context.get("google_error_kind") != _ALLOWANCE_KIND:
        return None
    if result.get("should_fallback") is True:
        return result
    return {**result, "should_fallback": True}


def _hook_for_profile(profile):
    def transform_api_error_classification(*, provider="", model="", status_code=None,
                                           error_type="", error_code="", error_message="",
                                           error_body=None, error=None, **kwargs):
        if str(provider or "").strip().lower() != TARGET_PROVIDER:
            return None
        hook = getattr(profile, "classify_api_error", None)
        if not callable(hook):
            return None
        body = error_body if isinstance(error_body, dict) and error_body else None
        result = hook(error, status_code=status_code, error_code=error_code,
                      message=error_message or "", body=body, model=model)
        return _flip(result)

    transform_api_error_classification._ch_allowance_overlay = True
    return transform_api_error_classification


def register(ctx=None):
    """Attach the allowance-only wrapper to the google-ai-ultra profile (idempotent)."""
    try:
        from providers import get_provider_profile
    except Exception:
        return
    try:
        profile = get_provider_profile(TARGET_PROVIDER)
    except Exception:
        return
    if profile is None:
        return
    current = getattr(profile, "classify_api_error", None)
    if not callable(current):
        return
    wrapped = wrap_classify(current)
    if wrapped is not current:
        try:
            profile.classify_api_error = wrapped
        except Exception:
            pass
    if getattr(profile, "classify_api_error", None) is wrapped:
        return
    if ctx is not None and hasattr(ctx, "register_hook") and id(profile) not in _HOOKS_REGISTERED:
        ctx.register_hook("transform_api_error_classification", _hook_for_profile(profile))
        _HOOKS_REGISTERED.append(id(profile))
