#!/usr/bin/python3 -I
"""A stand-in vps-backup for CI's AlmaLinux rehearsal of role vps_app_host (tests/test_vps_alma_rollback.sh,
docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md). Installed in place of the role's vps-backup.py through
vps_app_host_backup_src, on the stand-in host only.

It makes the same host changes as the real `switch`, in the same order, but moves no app data: the rehearsal host has
no app secrets and no app data, and the backup and restore steps are tested on their own in test_vps_backup.sh.
  switch docker   host Valkey off; Docker and the guard on; the real `addresses docker`; the project up; runtime
                  file `docker`; every app's Quadlet files removed and their systemd reloaded (the real cutover does)
  switch podman   the project down; the guard, Docker's socket and Docker off; the real `addresses podman`; host
                  Valkey on if its password file exists; runtime file `podman`. No app unit is started: none has secrets
  backup          passes (the real one needs app data; test_vps_backup.sh tests it)
  check-recent    passes (the real check needs a recent backup)
  addresses <rt>  the real one
  proofs          docker: every container of the project runs; podman: nothing to prove without secrets
Every call is written to /var/lib/vps-apply/standin.log, one line each, for the test to read.
"""
import os
import pwd
import subprocess
import sys
from pathlib import Path

WORK = Path("/var/lib/vps-apply")
REAL = "/usr/local/libexec/vps-backup-real"
COMPOSE = ["docker", "compose", "--project-directory", "/opt/vps-apps"]
APPS = ("omniroute", "openclaw", "hermes", "paperclip")


def log(msg):
    with open(WORK / "standin.log", "a") as f:
        f.write(msg + "\n")
    print(f"vps-backup (stand-in): {msg}", flush=True)


def run(argv):
    r = subprocess.run(argv, capture_output=True, text=True)
    if r.returncode != 0:
        log(f"FAIL {' '.join(argv)}: {r.stderr.strip()[-300:]}")
        sys.exit(1)
    return r.stdout


def user_reload(app):
    uid = pwd.getpwnam(app).pw_uid
    run(["runuser", "-u", app, "--", "env", f"XDG_RUNTIME_DIR=/run/user/{uid}", "systemctl", "--user", "daemon-reload"])


def set_runtime(rt):
    (WORK / "runtime").write_text(rt + "\n")


def runtime():
    p = WORK / "runtime"
    return "docker" if p.is_file() and p.read_text().strip() == "docker" else "podman"


def main(argv):
    log(" ".join(argv))
    match argv:
        case ["backup"] | ["check-recent"]:
            return 0
        case ["addresses", "docker" | "podman" as rt]:
            print(run([sys.executable, "-I", REAL, "addresses", rt]), end="")
            return 0
        case ["proofs"]:
            if runtime() == "docker":
                want = set(run([*COMPOSE, "config", "--services"]).split())
                running = set(run([*COMPOSE, "ps", "--status", "running", "--services"]).split())
                if want != running:
                    log(f"FAIL proofs: not running: {sorted(want - running)}")
                    return 1
            log(f"proofs ({runtime()}): pass")
            return 0
        case ["switch", "docker"]:
            if runtime() == "docker":
                return 0
            run(["systemctl", "disable", "--now", "valkey"])
            run(["systemctl", "enable", "--now", "docker"])
            run(["systemctl", "enable", "vps-apps-docker-user"])
            run(["systemctl", "restart", "vps-apps-docker-user"])
            run([sys.executable, "-I", REAL, "addresses", "docker"])
            run([*COMPOSE, "up", "-d", "--wait"])
            set_runtime("docker")
            for app in APPS:
                for unit in (Path(pwd.getpwnam(app).pw_dir) / ".config/containers/systemd").glob("*.container"):
                    unit.unlink()
                user_reload(app)
            log("switch docker: pass")
            return 0
        case ["switch", "podman"]:
            if runtime() == "podman":
                return 0
            run([*COMPOSE, "down"])
            run(["systemctl", "disable", "--now", "vps-apps-docker-user", "docker.socket", "docker"])
            run([sys.executable, "-I", REAL, "addresses", "podman"])
            if Path("/etc/valkey/vps-secret.conf").is_file():
                run(["systemctl", "enable", "--now", "valkey"])
            set_runtime("podman")
            log("switch podman: pass")
            return 0
    log("usage")
    return 2


if __name__ == "__main__":
    if os.geteuid() != 0:
        sys.exit("vps-backup (stand-in): run it as root")
    sys.exit(main(sys.argv[1:]))
