"""Minimal GeminiAPIError stub for the vendored error_policy.py fixture.

Only what error_from_decision() constructs. Every other name raises so a test
cannot silently depend on the real native adapter.
"""


class GeminiAPIError(Exception):
    def __init__(self, message="", *, code=None, status_code=None, response=None,
                 retry_after=None, details=None):
        super().__init__(message)
        self.message = message
        self.code = code
        self.status_code = status_code
        self.response = response
        self.retry_after = retry_after
        self.details = details


def _response_text(response):
    raise AssertionError("native_adapter._response_text is not stubbed for this test")


def __getattr__(name):
    if name.startswith("__"):
        raise AttributeError(name)
    raise AssertionError(f"native_adapter.{name} is not stubbed for this test")
