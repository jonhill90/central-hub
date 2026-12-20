"""Stub for the account store imported lazily by the v1.2.0 error_policy.py fixture.

Importing error_policy.py builds DEFAULT_COOLDOWN_TRACKER, which calls
GoogleAccountStore().cooldown_store_path(); returning None is the only use a
test needs. Every other call raises AssertionError and is counted.
"""

CALLS = []


def _fail(name):
    def fail(*args, **kwargs):
        CALLS.append(name)
        raise AssertionError(f"account_store.{name} must not be called by overlay tests")
    return fail


class GoogleAccountStore:
    def __init__(self, *args, **kwargs):
        CALLS.append("GoogleAccountStore.__init__")

    def cooldown_store_path(self):
        CALLS.append("GoogleAccountStore.cooldown_store_path")
        return None

    def __getattr__(self, name):
        return _fail(f"GoogleAccountStore.{name}")


_ensure_private_dir = _fail("_ensure_private_dir")
_path_lock = _fail("_path_lock")
_atomic_write_private_json = _fail("_atomic_write_private_json")


def __getattr__(name):
    if name.startswith("__"):
        raise AttributeError(name)
    return _fail(name)
