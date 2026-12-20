"""Wrapper that lets only Google AI Ultra allowance_limit verdicts fall back.

The vendor classifier returns should_fallback=False for a spent monthly allowance.
Core then stamps hook_declines_fallback and refuses to walk fallback_model. This
wrapper copies the verdict dict only for kind allowance_limit and sets
should_fallback=True; every other kind, an already-True verdict, and non-dict
results come back as the same object. It never mutates the vendor dict.
"""


def wrap_classify(original):
    """Return a classify_api_error wrapper around *original* (idempotent)."""
    if getattr(original, "_ch_allowance_overlay", False):
        return original

    def classify_api_error(*args, **kwargs):
        result = original(*args, **kwargs)
        if not isinstance(result, dict):
            return result
        context = result.get("error_context")
        if not isinstance(context, dict) or context.get("google_error_kind") != "allowance_limit":
            return result
        if result.get("should_fallback") is True:
            return result
        return {**result, "should_fallback": True}

    classify_api_error._ch_allowance_overlay = True
    classify_api_error.__wrapped__ = original
    classify_api_error.__name__ = getattr(original, "__name__", "classify_api_error")
    classify_api_error.__doc__ = getattr(original, "__doc__", None)
    return classify_api_error
