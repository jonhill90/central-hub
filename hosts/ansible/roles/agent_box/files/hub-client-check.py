"""Check private client inputs without reading or logging their contents."""

import os
import stat
import sys
from pathlib import Path


def check(zone, client):
    allowed = {f"https://hub.{zone}"}
    files = [f"{client}.env"]
    if client in ("hub-harness-worker", "hub-pack-probe"):
        allowed.add(f"https://loop-worker.apps.c1.prod.{zone}")
        files.append("worker-token")
    if os.environ.get("LOOP_ENGINE_HUB_URL") not in allowed:
        raise SystemExit("Unexpected Hub endpoint")
    for name in files:
        info = (Path.home() / ".config" / "central-hub" / name).lstat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600):
            raise SystemExit("Expected session-owned mode 0600 regular file")


if __name__ == "__main__":
    check(*sys.argv[1:])
