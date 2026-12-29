#!/usr/bin/env python3
"""Pull worker for loop-engine /workbench/harness running Hermes & OpenClaw via docker exec.

Pure Python stdlib. Polls the configured HTTPS hub URL over tcp:443 only
(or http to loopback with --allow-loopback-http for tests); no redirects followed and shell=False always.
"""

from __future__ import annotations

import argparse, http.client, ipaddress, json, os, re, signal, stat, subprocess, sys, threading, time, urllib.parse
from dataclasses import dataclass
from typing import Any

HARNESSES = ("hermes", "openclaw")
DEFAULT_WORKER_ID, DEFAULT_HOST_LABEL, DEFAULT_DOCKER_BIN = "vps-palapapps01", "palapapps01", "/usr/bin/docker"

WORKER_ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
CONTAINER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")
MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$")
SECRET_RE = re.compile(
    r"(?i)(bearer\s+[A-Za-z0-9._\-]{8,}|sk-[A-Za-z0-9_\-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|"
    r"(?:api[_-]?key|token|secret|password)\s*[=:]\s*['\"]?[A-Za-z0-9._\-/+=]{8,}['\"]?)"
)
JSON_SECRET_RE = re.compile(
    r'(?i)("(?:password|passwd|token|secret|api[_-]?key|authorization|bearer|private[_-]?key)"\s*:\s*)"(?:\\.|[^"\\])*(?:"|\\?$)'
)

MAX_OUTPUT_BYTES, MAX_ERROR_CHARS = 64 * 1024, 1000
MAX_TIMEOUT_SEC, REQUEST_TIMEOUT_SEC, REGISTER_EVERY_SEC = 180.0, 30.0, 30.0


class WorkerError(Exception):
    """Configuration or protocol error; message never includes tokens or prompts."""


def redact_secrets(text: str, token: str = "") -> str:
    out = JSON_SECRET_RE.sub(r'\1"[REDACTED]"', text)
    out = SECRET_RE.sub("[REDACTED]", out)
    return out.replace(token, "[REDACTED]") if token else out


def _trim_utf8_bytes(text: str, max_bytes: int) -> str:
    if max_bytes <= 0:
        return ""
    encoded = text.encode("utf-8")
    if len(encoded) <= max_bytes:
        return text
    return encoded[:max_bytes].decode("utf-8", errors="ignore")


def validate_hub_url(url: str, allow_loopback_http: bool = False) -> urllib.parse.SplitResult:
    split = urllib.parse.urlsplit(url)
    if split.scheme not in ("https", "http") or not split.hostname or split.query or split.fragment or "@" in split.netloc:
        raise WorkerError("--hub-url must be https with a host and no user, query, or fragment")
    try:
        port = split.port
    except ValueError:
        raise WorkerError("--hub-url has an invalid port") from None
    if split.scheme == "http":
        try:
            loopback = ipaddress.ip_address(split.hostname).is_loopback
        except ValueError:
            loopback = split.hostname == "localhost"
        if not (allow_loopback_http and loopback):
            raise WorkerError("--hub-url must be https (http allowed only on loopback with --allow-loopback-http)")
    elif port not in (None, 443):
        raise WorkerError("--hub-url must use port 443 (D-0046 rule 3)")
    return split


def validate_container(name: str) -> str:
    if not CONTAINER_RE.fullmatch(name):
        raise WorkerError("invalid container name")
    return name


def validate_model_hint(model_hint: str | None) -> str | None:
    if model_hint is None or model_hint == "":
        return None
    if not isinstance(model_hint, str) or model_hint != model_hint.strip() or model_hint.startswith("-") or not MODEL_RE.fullmatch(model_hint):
        raise WorkerError("invalid model_hint")
    return model_hint


def read_token(path: str) -> str:
    try:
        info = os.stat(path)
    except OSError:
        raise WorkerError("--token-file cannot be read") from None
    if info.st_mode & (stat.S_IRWXG | stat.S_IRWXO):
        raise WorkerError("--token-file must not be readable by group or others (chmod 600)")
    try:
        with open(path, encoding="utf-8") as fh:
            token = fh.read().strip()
    except (OSError, UnicodeDecodeError):
        raise WorkerError("--token-file cannot be read") from None
    if len(token) < 16 or any(ch.isspace() for ch in token):
        raise WorkerError("--token-file holds no valid token")
    return token


def build_invocation(harness: str, *, docker_bin: str = DEFAULT_DOCKER_BIN,
                     hermes_container: str = "hermes", openclaw_container: str = "openclaw",
                     model_hint: str | None = None) -> list[str]:
    safe_model = validate_model_hint(model_hint)
    if harness == "hermes":
        argv = [docker_bin, "exec", "-i", "-u", "hermes", validate_container(hermes_container),
                "hermes", "chat", "--query-file", "-", "--oneshot", "-Q"]
    elif harness == "openclaw":
        argv = [docker_bin, "exec", "-i", "-u", "openclaw", validate_container(openclaw_container),
                "openclaw", "agent", "exec", "--message-file", "-", "--no-auth-env-only"]
    else:
        raise WorkerError(f"unsupported harness: {harness}")
    if safe_model:
        argv.extend(["--model", safe_model])
    return argv


@dataclass
class Answer:
    status: int
    body: dict[str, Any] | None


class HubClient:
    def __init__(self, hub_url: str, token: str, timeout: float = REQUEST_TIMEOUT_SEC,
                 allow_loopback_http: bool = False) -> None:
        self._url = validate_hub_url(hub_url, allow_loopback_http=allow_loopback_http)
        self._token, self._timeout = token, timeout

    def __repr__(self) -> str:
        return f"HubClient({self._url.scheme}://{self._url.hostname})"

    def post(self, path: str, body: dict[str, Any]) -> Answer:
        conn_cls = http.client.HTTPSConnection if self._url.scheme == "https" else http.client.HTTPConnection
        conn = conn_cls(self._url.hostname, self._url.port, timeout=self._timeout)
        try:
            conn.request("POST", self._url.path.rstrip("/") + path, body=json.dumps(body).encode("utf-8"), headers={
                "Authorization": f"Bearer {self._token}", "Content-Type": "application/json",
                "Accept": "application/json", "User-Agent": "vps-harness-worker", "Connection": "close",
            })
            resp = conn.getresponse()
            raw = resp.read(8 * 1024 * 1024)
        except (OSError, http.client.HTTPException) as exc:
            raise WorkerError(f"hub unreachable ({exc.__class__.__name__})") from None
        finally:
            conn.close()
        if 300 <= resp.status < 400:
            raise WorkerError("hub returned a redirect, which is refused")
        try:
            parsed = json.loads(raw.decode("utf-8")) if raw else None
        except (UnicodeDecodeError, ValueError):
            parsed = None
        return Answer(resp.status, parsed if isinstance(parsed, dict) else None)


class VPSHarnessWorker:
    def __init__(self, client: HubClient, token: str, worker_id: str, harnesses: list[str], *,
                 host_label: str = DEFAULT_HOST_LABEL, docker_bin: str = DEFAULT_DOCKER_BIN,
                 hermes_container: str = "hermes", openclaw_container: str = "openclaw",
                 job_timeout: float = MAX_TIMEOUT_SEC, poll_interval: float = 2.0) -> None:
        if not WORKER_ID_RE.fullmatch(worker_id) or not WORKER_ID_RE.fullmatch(host_label):
            raise WorkerError("invalid --worker-id or --host-label")
        if not harnesses or any(h not in HARNESSES for h in harnesses) or len(set(harnesses)) != len(harnesses):
            raise WorkerError(f"--harnesses must be a unique subset of {','.join(HARNESSES)}")
        self.client, self._token = client, token
        self.worker_id, self.host_label, self.harnesses = worker_id, host_label, list(harnesses)
        self.docker_bin = docker_bin
        self.hermes_container, self.openclaw_container = validate_container(hermes_container), validate_container(openclaw_container)
        self.job_timeout = min(MAX_TIMEOUT_SEC, max(1.0, float(job_timeout)))
        self.poll_interval = max(0.2, float(poll_interval))
        self.stopping, self._child, self._child_lock, self.jobs_done = threading.Event(), None, threading.Lock(), 0

    def _log(self, msg: str) -> None:
        sys.stderr.write(f"vps-harness-worker: {redact_secrets(msg, self._token)}\n")

    def stop(self, *_args: Any) -> None:
        self.stopping.set()
        self._stop_child(wait=False)

    def _stop_child(self, wait: bool = True) -> None:
        with self._child_lock:
            child = self._child
        if child is None or child.poll() is not None:
            return
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except OSError:
            child.terminate()
        if wait:
            try:
                child.wait(5)
            except subprocess.TimeoutExpired:
                child.kill()

    def register(self, status: str = "online") -> None:
        ans = self.client.post("/workbench/harness/workers/register", {
            "worker_id": self.worker_id, "display_name": self.worker_id,
            "host_label": self.host_label, "harnesses": self.harnesses, "status": status,
        })
        if ans.status != 200:
            raise WorkerError(f"register failed (HTTP {ans.status})")

    def poll(self) -> dict[str, Any] | None:
        ans = self.client.post("/workbench/harness/poll", {"worker_id": self.worker_id, "harnesses": self.harnesses})
        if ans.status == 204:
            return None
        if ans.status != 200 or not ans.body or not isinstance(ans.body.get("job"), dict):
            raise WorkerError(f"poll failed (HTTP {ans.status})")
        return ans.body["job"]

    def _heartbeat(self, job_id: str, lease_seconds: Any, lost: threading.Event, done: threading.Event) -> None:
        every = max(1.0, float(lease_seconds if isinstance(lease_seconds, (int, float)) else 120) / 4)
        while not done.wait(every):
            try:
                ans = self.client.post(f"/workbench/harness/jobs/{job_id}/heartbeat",
                                       {"worker_id": self.worker_id, "status": "running", "note": "running"})
            except WorkerError:
                continue
            if ans.status == 409:
                lost.set()
                self._stop_child()
                return

    def _execute(self, job: dict[str, Any]) -> tuple[str, str | None, str | None]:
        prompt = job.get("prompt_text") or ""
        if "\x00" in prompt:
            return "failed", None, "prompt contained NUL byte"
        ctx = job.get("context") if isinstance(job.get("context"), dict) else {}
        model_hint = ctx.get("model_hint") if isinstance(ctx.get("model_hint"), str) else None
        try:
            argv = build_invocation(str(job.get("harness", "")), docker_bin=self.docker_bin,
                                    hermes_container=self.hermes_container,
                                    openclaw_container=self.openclaw_container, model_hint=model_hint)
            child = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     shell=False, text=False, start_new_session=True)
        except (WorkerError, OSError) as exc:
            return "failed", None, str(exc) if isinstance(exc, WorkerError) else f"docker exec failed ({exc.__class__.__name__})"
        with self._child_lock:
            self._child = child
        lock = threading.Lock()
        used = [0]
        chunks: dict[str, list[bytes]] = {"out": [], "err": []}

        def _drain(stream: Any, key: str) -> None:
            try:
                while True:
                    data = stream.read(4096)
                    if not data:
                        break
                    with lock:
                        rem = MAX_OUTPUT_BYTES - used[0]
                        if rem > 0:
                            take = data[:rem]
                            chunks[key].append(take)
                            used[0] += len(take)
            finally:
                try:
                    stream.close()
                except OSError:
                    pass

        def _feed_stdin() -> None:
            try:
                if child.stdin is not None:
                    child.stdin.write(prompt.encode("utf-8"))
                    child.stdin.close()
            except OSError:
                pass

        t_in = threading.Thread(target=_feed_stdin, daemon=True)
        t_out = threading.Thread(target=_drain, args=(child.stdout, "out"), daemon=True)
        t_err = threading.Thread(target=_drain, args=(child.stderr, "err"), daemon=True)
        t_in.start()
        t_out.start()
        t_err.start()
        try:
            child.wait(timeout=self.job_timeout)
        except subprocess.TimeoutExpired:
            self._stop_child()
            t_in.join(2)
            t_out.join(2)
            t_err.join(2)
            return "failed", None, f"job exceeded {int(self.job_timeout)}s timeout"
        finally:
            with self._child_lock:
                self._child = None
        t_in.join(2)
        t_out.join(5)
        t_err.join(5)
        out = redact_secrets(b"".join(chunks["out"]).decode("utf-8", errors="ignore"), self._token)
        err = redact_secrets(b"".join(chunks["err"]).decode("utf-8", errors="ignore"), self._token)
        out = _trim_utf8_bytes(out, MAX_OUTPUT_BYTES)
        err = _trim_utf8_bytes(err, max(0, MAX_OUTPUT_BYTES - len(out.encode("utf-8"))))
        if child.returncode != 0 or not out.strip():
            why = f"exit code {child.returncode}" if child.returncode != 0 else "no output"
            tail = err.strip()[-MAX_ERROR_CHARS:]
            return "failed", None, f"harness failed ({why})" + (f": {tail}" if tail else "")
        return "completed", out.strip(), None

    def run_once(self) -> str | None:
        job = self.poll()
        if job is None:
            return None
        job_id, lost, done, started = str(job["job_id"]), threading.Event(), threading.Event(), time.monotonic()
        beat = threading.Thread(target=self._heartbeat, args=(job_id, job.get("lease_seconds", 120), lost, done), daemon=True)
        beat.start()
        try:
            status, result, error = self._execute(job)
        finally:
            done.set()
            beat.join(5)
        duration_ms = int((time.monotonic() - started) * 1000)
        if lost.is_set():
            return "lost"
        payload: dict[str, Any] = {"worker_id": self.worker_id, "status": status, "duration_ms": duration_ms}
        payload["result_text" if status == "completed" else "error_text"] = result if status == "completed" else error
        ans = self.client.post(f"/workbench/harness/jobs/{job_id}/complete", payload)
        self.jobs_done += 1
        self._log(f"job {job_id} {status} in {duration_ms}ms (HTTP {ans.status})")
        return status if ans.status == 200 else "lost"

    def run(self, max_jobs: int | None = None) -> int:
        self.register("online")
        last_reg, idle = time.monotonic(), self.poll_interval
        try:
            while not self.stopping.is_set() and (max_jobs is None or self.jobs_done < max_jobs):
                try:
                    if time.monotonic() - last_reg >= REGISTER_EVERY_SEC:
                        self.register("online")
                        last_reg = time.monotonic()
                    outcome = self.run_once()
                except WorkerError as exc:
                    self._log(str(exc))
                    outcome, idle = None, min(30.0, idle * 2)
                else:
                    idle = self.poll_interval
                if outcome is None:
                    self.stopping.wait(idle)
        finally:
            try:
                self.register("offline")
            except WorkerError:
                pass
        return 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description="VPS Hermes/OpenClaw pull worker for loop-engine")
    p.add_argument("--hub-url", required=True)
    p.add_argument("--token-file", required=True)
    p.add_argument("--worker-id", default=DEFAULT_WORKER_ID)
    p.add_argument("--harnesses", default=",".join(HARNESSES))
    p.add_argument("--host-label", default=DEFAULT_HOST_LABEL)
    p.add_argument("--docker-bin", default=DEFAULT_DOCKER_BIN)
    p.add_argument("--hermes-container", default="hermes")
    p.add_argument("--openclaw-container", default="openclaw")
    p.add_argument("--job-timeout", type=float, default=MAX_TIMEOUT_SEC)
    p.add_argument("--poll-interval", type=float, default=2.0)
    p.add_argument("--max-jobs", type=int)
    p.add_argument("--allow-loopback-http", action="store_true",
                   help="Allow http:// only on loopback addresses (tests only)")
    args = p.parse_args(argv)
    try:
        token = read_token(os.path.expanduser(args.token_file))
        worker = VPSHarnessWorker(
            HubClient(args.hub_url, token, allow_loopback_http=args.allow_loopback_http), token, args.worker_id,
            [h.strip() for h in args.harnesses.split(",") if h.strip()],
            host_label=args.host_label, docker_bin=args.docker_bin,
            hermes_container=args.hermes_container, openclaw_container=args.openclaw_container,
            job_timeout=args.job_timeout, poll_interval=args.poll_interval,
        )
    except WorkerError as exc:
        sys.stderr.write(f"vps-harness-worker: {exc}\n")
        return 2
    signal.signal(signal.SIGTERM, worker.stop)
    signal.signal(signal.SIGINT, worker.stop)
    return worker.run(args.max_jobs)


if __name__ == "__main__":
    raise SystemExit(main())
