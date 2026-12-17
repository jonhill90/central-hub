"""A stand-in host for vps-backup (hosts/ansible/roles/vps_app_host/files/vps-backup.py), shared by test_vps_backup.sh
and test_vps_apply.sh. load(src, t) imports vps-backup with its paths under folder t, its users' uids made up (a
chown is recorded, never made), its subprocess calls recorded in order and answered by a stand-in PostgreSQL, Podman,
Docker, systemd and `vps-apply status`, and Valkey's loopback port served by a stand-in that speaks RESP. `tar` is the
real one. Nothing here touches the host.
"""
import importlib.machinery
import importlib.util
import itertools
import os
import shutil
import socket
import subprocess
import threading
import time
import types
from pathlib import Path

USERS = ("omniroute", "openclaw", "hermes", "paperclip", "valkey")


class Valkey:
    """RESP on 127.0.0.1: AUTH, LASTSAVE, BGSAVE (which writes dump.rdb) and INFO persistence. mode `ok` finishes a
    save at once; `stuck` leaves it in progress; `failed` finishes it with rdb_last_bgsave_status:err."""

    def __init__(self, rdb, password):
        self.rdb, self.password, self.mode = Path(rdb), password, "ok"
        self.lastsave, self.in_progress, self.status, self.saves = 1000, 0, "ok", 0
        self.srv = socket.create_server(("127.0.0.1", 0))
        self.port = self.srv.getsockname()[1]
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                conn, _ = self.srv.accept()
            except OSError:
                return
            threading.Thread(target=self.client, args=(conn,), daemon=True).start()

    def client(self, conn):
        f = conn.makefile("rb")
        with conn:
            while True:
                head = f.readline()
                if not head.startswith(b"*"):
                    return
                args = []
                for _ in range(int(head[1:])):
                    n = int(f.readline()[1:])
                    args.append(f.read(n + 2)[:-2].decode())
                conn.sendall(self.answer(*args))

    def answer(self, cmd, *rest):
        cmd = cmd.upper()
        if cmd == "AUTH":
            return b"+OK\r\n" if rest == (self.password,) else b"-WRONGPASS invalid password\r\n"
        if cmd == "LASTSAVE":
            return b":%d\r\n" % self.lastsave
        if cmd == "BGSAVE":
            if self.mode == "stuck":
                self.in_progress = 1
            else:
                self.saves += 1
                self.rdb.write_bytes(b"REDIS0011-save-%d-" % self.saves + os.urandom(32))
                self.lastsave += 1
                self.status = "ok" if self.mode == "ok" else "err"
            return b"+Background saving started\r\n"
        if cmd == "INFO":
            body = (f"# Persistence\r\nrdb_bgsave_in_progress:{self.in_progress}\r\n"
                    f"rdb_last_bgsave_status:{self.status}\r\n").encode()
            return b"$%d\r\n%s\r\n" % (len(body), body)
        return b"-ERR unknown command\r\n"

    def close(self):
        self.srv.close()


class Host:
    """Records every command vps-backup runs (calls, the folder each runs from in cwds, and marks in events) and
    answers it."""

    def __init__(self, m, t):
        self.m, self.t = m, t
        self.calls, self.events, self.chowns, self.cwds = [], [], [], []
        self.rows = {"public.companies": "2", "public.agents": "5"}
        self.dumped, self.restored = None, None
        self.list_ok, self.fail_on, self.euid = True, set(), 0
        self.status = []
        self.volumes = {}
        self.docker_active = False
        self.docker_containers = set()
        self.docker_inspect_error = False

    def mark(self, event):
        self.events.append(event)

    def uid(self, name):
        return 20000 + USERS.index(name) if name in USERS else 29999

    def home(self, name):
        return self.t / "home" / name

    def volume(self, name):
        return self.volumes.setdefault(name, self.t / "volumes" / name)

    def run(self, argv, stdin=None, stdout=None, stderr=None, timeout=None, **kw):
        argv = [str(a) for a in argv]
        capture = stdout in (None, subprocess.PIPE)
        self.calls.append(argv)
        self.cwds.append(kw.get("cwd"))
        self.events.append(" ".join(argv))
        out = b""
        if any(f in " ".join(argv) for f in self.fail_on):
            return subprocess.CompletedProcess(argv, 1, b"" if capture else None, b"")
        if "tar" in argv:
            return subprocess.run(argv[argv.index("tar"):], stdin=stdin, stdout=stdout if not capture else subprocess.PIPE,
                                  stderr=subprocess.PIPE)
        if "pg_dump" in argv:
            self.dumped = dict(self.rows)
            stdout.write(b"PGDMP-stand-in " + repr(sorted(self.dumped.items())).encode())
            return subprocess.CompletedProcess(argv, 0, None, b"")
        if "pg_restore" in argv and "--list" in argv:
            stdin.read()
            return subprocess.CompletedProcess(argv, 0 if self.list_ok else 1, b";\n; Archive\n1; TABLE\n" if self.list_ok else b"", b"")
        if "pg_restore" in argv:
            stdin.read()
            self.rows = dict(self.restored if self.restored is not None else self.dumped or {})
        elif "psql" in argv:
            out = "".join(f"{k}|{v}\n" for k, v in sorted(self.rows.items())).encode()
        elif "volume" in argv and "inspect" in argv:
            out = str(self.volume(argv[-1])).encode()
        elif argv[-3:-1] == ["volume", "rm"] or argv[-4:-2] == ["volume", "rm"]:
            shutil.rmtree(self.volume(argv[-1]), ignore_errors=True)
        elif argv[-2:-1] == ["create"] and "volume" in argv:
            self.volume(argv[-1]).mkdir(parents=True, exist_ok=True)
        elif argv[:1] == [self.m.VPS_APPLY] and argv[1:] == ["status"]:
            out = "".join(f"vps-apply: {x}\n" for x in self.status).encode()
        elif argv[:3] == ["systemctl", "is-active", "--quiet"] and argv[3:] == ["docker"]:
            return subprocess.CompletedProcess(argv, 0 if self.docker_active else 3, b"" if capture else None, b"")
        elif argv[:2] == ["docker", "inspect"]:
            if self.docker_inspect_error:
                return subprocess.CompletedProcess(argv, 1, b"" if capture else None, b"Cannot connect to the Docker daemon\n")
            if argv[-1] in self.docker_containers:
                return subprocess.CompletedProcess(argv, 0, b"true\n" if capture else None, b"")
            return subprocess.CompletedProcess(argv, 1, b"" if capture else None, f"Error: No such object: {argv[-1]}\n".encode())
        return subprocess.CompletedProcess(argv, 0, out if capture else None, b"")


class OS:
    """The os module for vps-backup, with chown recorded (never made) and geteuid set by the test."""

    def __init__(self, host):
        self.host = host

    def __getattr__(self, name):
        return getattr(os, name)

    def chown(self, path, uid, gid):
        self.host.chowns.append((Path(path).name, uid, gid))

    def geteuid(self):
        return self.host.euid


def load(src, t):
    t = Path(os.path.realpath(t))
    loader = importlib.machinery.SourceFileLoader("vps_backup", str(src))
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("vps_backup", loader))
    loader.exec_module(m)
    host = Host(m, t)
    for name in USERS[:4]:
        (host.home(name) / "data").mkdir(parents=True)
        (host.home(name) / ".config/vps-apps").mkdir(parents=True)
    m.WORK = t / "work"
    m.WORK.mkdir()
    m.BACKUPS = m.WORK / "backups"
    m.VALKEY_DATA = t / "valkey-data"
    m.VALKEY_DATA.mkdir()
    # restore_valkey's folder is a default argument, bound when the module loaded.
    m.restore_valkey.__defaults__ = (m.VALKEY_DATA,)
    m.VALKEY_SECRET = t / "vps-secret.conf"
    m.VALKEY_SECRET.write_text("requirepass valkey-pw-not-printed\n")
    m.CADDY_ENV = t / "caddy.env"
    m.VPS_APPLY = str(t / "vps-apply")
    valkey = Valkey(m.VALKEY_DATA / "dump.rdb", "valkey-pw-not-printed")
    m.VALKEY_PORT = valkey.port
    m.pwd = types.SimpleNamespace(getpwnam=lambda n: types.SimpleNamespace(pw_uid=host.uid(n), pw_dir=str(host.home(n))))
    m.grp = types.SimpleNamespace(getgrnam=lambda n: types.SimpleNamespace(gr_gid=host.uid(n)))
    m.os = OS(host)
    m.shutil = types.SimpleNamespace(copyfile=shutil.copyfile, rmtree=shutil.rmtree,
                                     chown=lambda p, u, g: host.chowns.append((Path(p).name, u, g)))
    m.subprocess = types.SimpleNamespace(run=host.run, PIPE=subprocess.PIPE, SubprocessError=subprocess.SubprocessError)
    # No waiting, and a clock for folder names that moves a second on each read, so no two backups share a name.
    tick = itertools.count(1)
    m.time = types.SimpleNamespace(time=time.time, monotonic=time.monotonic, strftime=time.strftime,
                                   gmtime=lambda: time.gmtime(time.time() + next(tick)), sleep=lambda s: None)
    return m, host, valkey
