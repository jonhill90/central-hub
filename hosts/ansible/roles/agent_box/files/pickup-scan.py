#!/usr/bin/env python3
"""The box pickup scan: it reads the notebook's task board and wakes a session only when a project has a new ready task.

  pickup-scan.py dry-run   scan once, print what it would post, post nothing, and remember nothing about what was posted
  pickup-scan.py run       scan once, print the findings, post the ones that are new
  pickup-scan.py show      print the last scan's report

Run as user `keys` through pickup-scan.sh (sudo, dry-run and show only) or the 10-minute timer (run or dry-run, as
agent_box_pickup_mode says; dry-run is the default). Installed root-owned by the agent_box role. No model runs here.

Once per run, over GitHub (an App token narrowed to the notebook, with Contents and Pull requests read), it reads
the task notes on the notebook's main and the files that its open pull requests change, in one GraphQL call, so no
checkout is needed and nothing is written. For each project named in /var/lib/agent-box/pickup.json it then:

  1. builds the project's ready list with this file's own copy of the board's selector (`ready` below; the same rules
     as `task_board.py next --all`, which test_pickup_scan.sh checks against a copy of that script): `state: ready`,
     `pickup: <project>`, a `done-when`, no `jon-action`, every `waits-on` task `done`, not changed by an open pull
     request; `plan-order` first, then the label. This copy is why the scan never runs code from the notebook's
     main under the App key.
  2. stops there if a task with `pickup: <project>` is `doing` (work in progress is capped at 1). If that claim is
     more than STALE_AGE old by its `doing-since`, or has none, that is a finding instead, and its text names the
     exit: `; reset it to ready by a PR`. The scan writes nothing to the notebook (its token is read-only). The stale
     claim also wakes a session: `pickup-note post-stale <project> <TASK-NNNN>`, the fixed comment
     `pickup: TASK-NNNN is stale for <project>.` on the standing pull request, once per claim (see below).
  3. otherwise announces the first task of the list, the one a worker would take, with
     `pickup-note post <project> <TASK-NNNN>`: one fixed comment on that project's standing pull request.
  4. posts that announcement again if nobody claims it: while the same task is still the first of the list and
     nothing is `doing`, the scan posts it again once REANNOUNCE_AGE (30 minutes) has passed since its last post, at
     most REANNOUNCE_POSTS (3) posts in all for that announcement. REANNOUNCE_AGE after the third post it adds the
     finding `unclaimed: TASK-NNNN (<project>) announced 3 times with no claim`. The posts' times and count are kept
     in the state file's `posts` (a post's time is the scan's own clock, to the minute). An announcement that drops
     out (claimed, done, or no longer first) loses its count, so if it returns it starts again at one post.

A finding is a line of text with no age or run time in it, so the same finding reads the same every run. Only an
announcement, a stale wake (key `stale <project> <label>`, its own key, apart from the ready key) or a finding that
was not in the last `run`'s set posts: an announcement through pickup-note, findings
through `checkpoint-note post <count>` (the checkpoint's own pull request). One that stays posts nothing; one that
drops out and comes back posts again; a failed post is tried again next run. After two runs in a row where that checkpoint post fails, the scan sends the same count through `ntfy-note post <count>`
(c1's ntfy, a publish-only token) once, and sends no more until a post succeeds, so an alert still reaches the owner
with GitHub blocked. The count of failed runs and whether the line went out are kept in the state file
(`post_fails`, `ntfy_sent`); a missing token or address is a printed line, and the next run tries again. A scan that cannot run, and a crash
of the scan, are findings too, so a broken scan never reads as a quiet board. `dry-run` never changes that memory,
so the first `run` after it still announces everything ready, and no repeat post is counted.
The hub dispatcher's wake (hub-fire.py) is rung for the next step of each project's loop, read from the board alone:
  claim  the project's first ready task, when nothing is doing (the announcement above);
  work   a doing task that is not stale, when no open notebook pull request changes its note and no pull request
         carries the line `Notebook-Work: TASK-NNNN` in its body;
  close  the same, when a merged pull request carries that line and none open does;
  repair a work pull request (or a claim or close pull request on the task's note) that sits as a green draft or red.
A doing task whose note has a `done-check:` line (one shell command) is gated before `close` is rung: the scan fetches
notebook main (its read token stays in this process) and pipes the archive and the command to pickup-gate.sh, which
unpacks it and runs the command as the keyless user pickup-gate with no network and a 120 second limit. PASS rings `close`. FAIL rings `work` again (at most
GATE_TRIES, counted once per main head, with the finding `gate: TASK-NNNN attempt N of 3 failed: <first output line>`);
the third failure rings nothing and leaves the claim to the stale reset. A task that was handed back is never retried.
A task with no `done-check:` closes as before, and `dry-run` never runs the command.
A doing task with an open pull request on its note, or an open work pull request, is waiting: nothing is rung. The
work pull requests are found by GitHub's search (the notebook and public repositories the scan's token can read).
A project with nothing to ring gets `ack`, which answers its open ring; a project whose work search failed gets neither,
so its open ring keeps its gap and the step is not rung twice.
Exit: 0 nothing new, 3 something new (the timer's unit counts 3 as success), 2 usage.
No token, key or note text is printed: only project names, task labels, note names and times.
"""
import base64
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

OWNER = "jonhill90"
NOTEBOOK = "agent-notebook"
TASKS = "01-notes/01t-tasks"
WORK_LINE = "Notebook-Work: %s"                     # the line a worker's work pull request carries in its body
STALE_AGE = datetime.timedelta(hours=3)             # a `doing` claim older than this is a finding (the work-in-progress cap's age)
REANNOUNCE_AGE = datetime.timedelta(minutes=30)     # an announcement nobody claimed is posted again after this long
MAX_CAP = 5                                         # the most tasks a project may have in flight at once (pickup.json "cap")
REANNOUNCE_POSTS = 3                                # at most this many posts in all for one announcement, then a finding
WATCH_PR_AGE = datetime.timedelta(minutes=10)       # a green, clean, open PR or a red head older than this is a finding
WATCH_CLAIM_AGE = datetime.timedelta(minutes=30)    # a `doing` claim with no open PR on its task file, older than this, is a finding
GATE_TRIES = 3                                      # a failed done-check rings work again at most this many times per task
GATE_SECONDS = 120                                  # pickup-gate.sh's limit for one done-check
GATE_SCRIPT = "/usr/local/libexec/agent-box/pickup-gate.sh"
RESET_HINT = "; reset it to ready by a PR"          # the exit from a stale claim, said in the finding
PROJECT = re.compile(r"^[a-z][a-z0-9-]{0,40}$")
LABEL = r"TASK-\d{4,}"
SINCE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})Z$")
NTFY_AFTER = 2                                      # consecutive failed findings posts before one ntfy line goes out
MAX_POST = 999                                      # checkpoint-note's largest count

KEYS = "/etc/agent-keys"
WORK = "/var/lib/agent-box"
LIBEXEC = "/usr/local/libexec/agent-box"
API = "https://api.github.com"


GATE_IN = {}    # the gate memory of the last run: {"<project> <label>": {head, fails, line}}


def now():
    return datetime.datetime.now(datetime.timezone.utc)


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


class ScanError(Exception):
    pass


# --- GitHub (the same small client as checkpoint-scan.py, kept as its own reviewed copy) ------------------------

def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def http(method, url, bearer, body=None):
    """One call. The token stays in this process (a header), never in a command line. Returns (status, parsed body)."""
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + bearer, "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "central-hub-pickup-scan"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        return e.code, None
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise ScanError("GitHub did not answer %s %s (%s)" % (method, url.split("?")[0], type(e).__name__))


class GitHub:
    """An installation token for the notebook with Contents and Pull requests read only, revoked by close()."""

    def __init__(self, checks=False):
        """checks=True also asks for Checks and Commit statuses (read), for the watch step's CI state alone. The App has
        Checks (read) on its installation; Commit statuses may not be accepted yet, so it is asked for first and dropped on a refusal."""
        settings = os.path.join(WORK, "ci-runner.json")
        try:
            app_id = str(json.load(open(settings))["github_app_id"])
        except (OSError, ValueError, KeyError):
            raise ScanError("%s is missing or holds no github_app_id" % settings)
        t = int(now().timestamp())
        head = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
        claims = b64url(json.dumps({"iat": t - 60, "exp": t + 540, "iss": app_id}).encode())
        signed = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.path.join(KEYS, "github-app.pem")],
                                input=(head + "." + claims).encode(), capture_output=True)
        if signed.returncode != 0:
            raise ScanError("the App key did not sign the JWT")
        jwt = head + "." + claims + "." + b64url(signed.stdout)
        code, inst = http("GET", "%s/repos/%s/%s/installation" % (API, OWNER, NOTEBOOK), jwt)
        if code != 200 or not isinstance(inst, dict):
            raise ScanError("no App installation on %s/%s (GitHub returned %s)" % (OWNER, NOTEBOOK, code))
        base = {"contents": "read", "pull_requests": "read"}
        asks = [dict(base, checks="read", statuses="read"), dict(base, checks="read")] if checks else [base]
        for perms in asks:
            code, tok = http("POST", "%s/app/installations/%s/access_tokens" % (API, inst["id"]), jwt,
                             {"repositories": [NOTEBOOK], "permissions": perms})
            if code == 201:
                break
        if code != 201 or not isinstance(tok, dict) or not tok.get("token"):
            raise ScanError("no read token for %s (GitHub returned %s)" % (NOTEBOOK, code))
        self.token = tok["token"]

    def graphql(self, query, variables):
        code, body = http("POST", API + "/graphql", self.token, {"query": query, "variables": variables})
        if code != 200 or not isinstance(body, dict) or body.get("errors"):
            errs = body.get("errors") if isinstance(body, dict) else None
            why = ""
            if isinstance(errs, list) and errs and isinstance(errs[0], dict):
                why = ": %s" % " ".join(("%s %s" % (errs[0].get("type", ""), errs[0].get("message", ""))).split())[:200]
            raise ScanError("GitHub's GraphQL API returned %s%s%s" % (code, " with errors" if errs else "", why))
        return body["data"]

    def close(self):
        try:
            http("DELETE", API + "/installation/token", self.token)
        except ScanError:
            pass


# --- The board's selector: this file's own copy of task_board.py's `ready` and `stale` -------------------------------

def labels(raw):
    return re.findall(LABEL, raw or "")


def front_matter(text):
    """The key: value lines between the first two `---` lines, quotes stripped, as the board's own reader does."""
    if not text.startswith("---\n"):
        return {}
    end = text.find("\n---", 4)
    out = {}
    for line in text[4:end].splitlines():
        m = re.match(r"^([A-Za-z][\w-]*):\s*(.*)$", line)
        if m:
            v = m.group(2).strip()
            if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
                v = v[1:-1]
            out[m.group(1)] = v
    return out


def load(notes):
    """[(label, fm)] for every task note, in file-name order; fm has 'file'. notes: [(file name, text)]."""
    out = []
    for name, text in sorted(notes):
        fm = front_matter(text)
        if fm.get("type") != "task":
            continue
        fm["file"] = "%s/%s" % (TASKS, name)
        out.append((fm.get("label", name), fm))
    return out


def ready(tasks, project, skip=()):
    """[(label, fm)] ready for one project, best first (plan-order, none last, then label)."""
    by = dict(tasks)
    out = []
    for label, fm in tasks:
        if fm.get("state") != "ready" or fm.get("pickup", "").strip() != project:
            continue
        if not fm.get("done-when", "").strip() or fm.get("jon-action", "").strip() or label in skip:
            continue
        if any(by.get(x, {}).get("state") != "done" for x in labels(fm.get("waits-on"))):
            continue
        po = fm.get("plan-order", "").strip()
        # the file name last, so two notes with one label (the notebook's checks refuse that) sort instead of crashing
        out.append(((int(po) if po.lstrip("-").isdigit() else 10 ** 9, label, fm["file"]), label, fm))
    return [(label, fm) for _, label, fm in sorted(out, key=lambda row: row[0])]


def minutes(since):
    m = SINCE.match(since or "")
    if not m:
        return None
    y, mo, d, h, mi = map(int, m.groups())
    try:
        t = datetime.datetime(y, mo, d, h, mi)
    except ValueError:
        return None
    return int((t - datetime.datetime(1970, 1, 1)).total_seconds() // 60)


def cap_of(cfg):
    """How many tasks a project may have in flight (doing, or claimed by an open pull request): pickup.json's `cap`,
    a whole number from 1 to MAX_CAP; 1 when it is missing or anything else."""
    c = cfg.get("cap") if isinstance(cfg, dict) else None
    return c if isinstance(c, int) and not isinstance(c, bool) and 1 <= c <= MAX_CAP else 1


def doing(tasks, project):
    """[(label, fm)] of the project's marked tasks that are in `doing`."""
    return [(label, fm) for label, fm in tasks
            if fm.get("state") == "doing" and fm.get("pickup", "").strip() == project]


# --- The scan --------------------------------------------------------------------------------------------------

BOARD = """query($o: String!, $n: String!, $p: String!) {
  repository(owner: $o, name: $n) {
    defaultBranchRef { target { ... on Commit {
      oid
      file(path: $p) { object { ... on Tree { entries { name type object { ... on Blob { text isTruncated } } } } } }
    } } }
    pullRequests(states: OPEN, first: 100) {
      pageInfo { hasNextPage }
      nodes { number files(first: 100) { pageInfo { hasNextPage } nodes { path } } }
    }
  }
}"""


WATCH = """query($o: String!, $n: String!) {
  repository(owner: $o, name: $n) {
    pullRequests(states: OPEN, first: 100) {
      pageInfo { hasNextPage }
      nodes { number isDraft mergeable
        commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } } }
    }
  }
}"""


WORK_PRS = """query($q: String!) {
  search(query: $q, type: ISSUE, first: 20) {
    nodes { ... on PullRequest { number state merged body repository { nameWithOwner } } }
  }
}"""

# The same search with each open PR's draft flag and check state. It needs a token with Checks (read), so it runs only
# for a doing task whose work PR is open, with its own token, apart from WORK_PRS: a refusal here never hides work or close.
REPAIR_PRS = """query($q: String!) {
  search(query: $q, type: ISSUE, first: 20) {
    nodes { ... on PullRequest { number state merged isDraft body
      commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } } } }
  }
}"""


# One open pull request's draft flag and check state, by number: for a claim or close PR (it changes the task note and
# carries no Notebook-Work line, so the search above cannot find it). Same Checks token as REPAIR_PRS.
REPAIR_NUM = """query($o: String!, $n: String!, $k: Int!) {
  repository(owner: $o, name: $n) { pullRequest(number: $k) { number state isDraft
    commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } } } }
}"""


def watch_prs(gh, t):
    """Findings for open PRs that sit: green and clean (W1), or red (W3). Read-only; no age or time in the text."""
    out = []
    data = gh.graphql(WATCH, {"o": OWNER, "n": NOTEBOOK})
    prs = (data.get("repository") or {}).get("pullRequests") or {}
    if (prs.get("pageInfo") or {}).get("hasNextPage"):
        out.append("scan error: watch saw only the first 100 open pull requests")
    for pr in prs.get("nodes") or []:
        if pr.get("isDraft"):
            continue
        nodes = (pr.get("commits") or {}).get("nodes") or []
        commit = (nodes[0] if nodes else {}).get("commit") or {}
        m = minutes(str(commit.get("committedDate", ""))[:16] + "Z")
        if m is None or minutes(iso(t)[:16] + "Z") - m < WATCH_PR_AGE.total_seconds() // 60:
            continue
        state = (commit.get("statusCheckRollup") or {}).get("state")
        if pr.get("mergeable") == "CONFLICTING":
            out.append("watch: pull request #%s has a merge conflict; main needs merging into its branch" % pr.get("number"))
        elif state == "SUCCESS" and pr.get("mergeable") == "MERGEABLE":
            out.append("watch: pull request #%s is green and clean but still open; it needs a merge or a reviewer pass" % pr.get("number"))
        elif state in ("FAILURE", "ERROR"):
            out.append("watch: pull request #%s has red checks and no newer push" % pr.get("number"))
    return out


def work_step(prs, label):
    """'work' | 'close' | 'wait' for a doing task, from the pull requests a search returned (body checked exactly)."""
    line = WORK_LINE % label
    mine = [pr for pr in prs if isinstance(pr, dict)
            and line in [x.strip() for x in str(pr.get("body") or "").splitlines()]]
    if any(pr.get("state") == "OPEN" for pr in mine):
        return "wait"
    if any(pr.get("merged") for pr in mine):
        return "close"
    return "work"


def repair_step(q, label, now, res):
    """'repair' when an open work PR of the task sits as a green draft or with red checks (see sits), else 'wait'.
    It reads check state with a Checks-capable token; if that read fails, the answer stays 'wait' and one finding says so."""
    wgh = None
    try:
        wgh = GitHub(checks=True)
        found = ((wgh.graphql(REPAIR_PRS, {"q": q}).get("search") or {}).get("nodes")) or []
    except ScanError as e:
        res["findings"].append("scan error: check state of the work pull request of %s: %s" % (label, e))
        return "wait"
    finally:
        if wgh is not None:
            wgh.close()
    line = WORK_LINE % label
    mine = [pr for pr in found if isinstance(pr, dict) and pr.get("state") == "OPEN"
            and line in [x.strip() for x in str(pr.get("body") or "").splitlines()]]
    return "repair" if any(sits(pr, now) for pr in mine) else "wait"


def done_check(fm):
    """The one-line shell command of a task note's `done-check:` front matter line, or ''."""
    v = str(fm.get("done-check", "")).strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        v = v[1:-1]
    return v if v and "\n" not in v and len(v) <= 500 else ""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


def fetch_main(token, oid):
    """The gzipped archive of notebook main at `oid`, as bytes. The read token goes only to api.github.com: the archive
    itself is fetched from the address GitHub redirects to, with no credential. Nothing is unpacked here."""
    if not re.fullmatch(r"[0-9a-f]{40}", oid or ""):
        raise ScanError("no valid main commit to check")
    req = urllib.request.Request("%s/repos/%s/%s/tarball/%s" % (API, OWNER, NOTEBOOK, oid), headers={
        "Authorization": "Bearer " + token, "Accept": "application/vnd.github+json", "User-Agent": "central-hub-pickup-scan"})
    try:
        urllib.request.build_opener(_NoRedirect).open(req, timeout=60)
        raise ScanError("GitHub gave no archive address")
    except urllib.error.HTTPError as e:
        where = e.headers.get("Location", "") if e.code in (301, 302, 307) else ""
    except (urllib.error.URLError, OSError) as e:
        raise ScanError("GitHub did not answer the archive request (%s)" % type(e).__name__)
    if not where.startswith("https://"):
        raise ScanError("GitHub gave no archive address")
    try:
        with urllib.request.urlopen(urllib.request.Request(where, headers={"User-Agent": "central-hub-pickup-scan"}), timeout=120) as r:
            return r.read()
    except (urllib.error.URLError, OSError) as e:
        raise ScanError("the archive did not download (%s)" % type(e).__name__)


def run_gate(cmd, archive):
    """(exit code, first output line): pickup-gate.sh gets the command (base64, first line) and the archive (the rest) on
    stdin, so no path crosses to root, unpacks it as the keyless user and runs `cmd` offline with a time limit.
    Exit 99 is the gate itself failing, not the check."""
    stdin = base64.b64encode(cmd.encode()) + b"\n" + archive
    p = subprocess.run(["sudo", "-n", GATE_SCRIPT], input=stdin, capture_output=True, timeout=GATE_SECONDS + 60)
    text = p.stdout.decode("utf-8", "replace")
    line = next((" ".join(x.split())[:120] for x in text.splitlines() if x.strip()), "no output")
    return p.returncode, "".join(c if c.isprintable() else " " for c in line)


def gate_step(gh, project, label, fm, oid, res, memory):
    """'close' | 'work' | 'wait' for a task whose work merged. Runs the task's done-check once per main head."""
    cmd = done_check(fm)
    if not cmd:
        return "close"
    k = "%s %s" % (project, label)
    mem = memory.get(k) if isinstance(memory.get(k), dict) else {}
    fails = mem.get("fails") if isinstance(mem.get("fails"), int) else 0
    if mem.get("head") == oid and fails:
        code = 1                                    # this head failed already: no second run, no second count
    else:
        try:
            code, line = run_gate(cmd, fetch_main(gh.token, oid))
        except (ScanError, subprocess.TimeoutExpired, OSError) as e:
            res["findings"].append("gate: %s could not run (%s); closing as before" % (label, type(e).__name__))
            return "close"
        if code == 99:
            res["findings"].append("gate: %s could not run (the gate failed); closing as before" % label)
            return "close"
        if code == 0:
            res["gate"].pop(k, None)
            return "close"
        fails += 1
        mem = {"head": oid, "fails": fails, "line": line}
    res["gate"][k] = mem
    if fails >= GATE_TRIES:
        res["findings"].append("gate: %s failed %d of %d tries: %s" % (label, fails, GATE_TRIES, mem.get("line", "")))
        return "wait"
    res["findings"].append("gate: %s attempt %d of %d failed: %s" % (label, fails, GATE_TRIES, mem.get("line", "")))
    return "work"
def repair_note(numbers, label, now, res):
    """'repair' when an open PR on the task's note (its claim or its close) sits as a green draft or red for WATCH_PR_AGE,
    else 'wait'. Like repair_step, a failed check read leaves 'wait' and one finding."""
    wgh = None
    try:
        wgh = GitHub(checks=True)
        for k in sorted(numbers):
            pr = (wgh.graphql(REPAIR_NUM, {"o": OWNER, "n": NOTEBOOK, "k": k}).get("repository") or {}).get("pullRequest") or {}
            if pr.get("state") == "OPEN" and sits(pr, now):
                return "repair"
    except ScanError as e:
        res["findings"].append("scan error: check state of the pull request on the note of %s: %s" % (label, e))
    finally:
        if wgh is not None:
            wgh.close()
    return "wait"


def sits(pr, now):
    """True when an open work PR is a green draft or has red checks, and its last commit is WATCH_PR_AGE old or older."""
    nodes = (pr.get("commits") or {}).get("nodes") or []
    commit = (nodes[0] if nodes else {}).get("commit") or {}
    state = (commit.get("statusCheckRollup") or {}).get("state")
    m = minutes(str(commit.get("committedDate", ""))[:16] + "Z")
    if m is None or now - m < WATCH_PR_AGE.total_seconds() // 60:
        return False
    return state == "FAILURE" or state == "ERROR" or (state == "SUCCESS" and pr.get("isDraft") is True)


def settings():
    """{project: {repo, number?}} from pickup.json, and the faults that make a project unusable."""
    path = os.path.join(WORK, "pickup.json")
    try:
        projects = json.load(open(path))["projects"]
        if not isinstance(projects, dict):
            raise ValueError
    except (OSError, ValueError, KeyError):
        raise ScanError("%s is missing or holds no projects" % path)
    faults, good = [], {}
    for name, cfg in sorted(projects.items()):
        if not PROJECT.match(name) or not isinstance(cfg, dict):
            faults.append("scan error: pickup.json names a project that is not a project name")
        else:
            good[name] = cfg
    return good, faults


def watching():
    """True when pickup.json switches the watch step on (`"watch": true`); off by default, read-only either way."""
    try:
        return json.load(open(os.path.join(WORK, "pickup.json"))).get("watch") is True
    except (OSError, ValueError, AttributeError):
        return False


def scan(t, mode):
    """{main, lists, capped, announce, findings}: the board read once, each project judged."""
    res = {"main": "", "lists": {}, "capped": {}, "announce": [], "stale": [], "steps": [], "held": [], "findings": [], "gate": dict(GATE_IN)}
    try:
        projects, faults = settings()
    except ScanError as e:
        res["findings"].append("scan error: %s" % e)
        return res
    res["findings"] += faults
    if not projects:
        return res
    try:
        gh = GitHub()
    except ScanError as e:
        res["findings"].append("scan error: %s" % e)
        return res
    try:
        return judge(gh, res, projects, t, mode)
    finally:
        gh.close()


def judge(gh, res, projects, t, mode):
    """The rest of scan, with the GitHub session open: the board, then each project."""
    try:
        data = gh.graphql(BOARD, {"o": OWNER, "n": NOTEBOOK, "p": TASKS})
    except ScanError as e:
        res["findings"].append("scan error: the board: %s" % e)
        return res
    if watching():
        wgh = None
        try:
            wgh = GitHub(checks=True)
            res["findings"] += watch_prs(wgh, t)
        except ScanError as e:
            res["findings"].append("scan error: watch: %s" % e)
        finally:
            if wgh is not None:
                wgh.close()
    repo = data.get("repository") or {}
    target = (repo.get("defaultBranchRef") or {}).get("target") or {}
    entries = (((target.get("file") or {}).get("object") or {}).get("entries"))
    if entries is None:
        res["findings"].append("scan error: %s is not on %s's main" % (TASKS, NOTEBOOK))
        return res
    res["main"] = str(target.get("oid", ""))
    notes = []
    for e in entries:
        name = e.get("name", "")
        if e.get("type") != "blob" or not name.endswith(".md"):
            continue
        blob = e.get("object") or {}
        if blob.get("text") is None or blob.get("isTruncated"):
            res["findings"].append("scan error: task note %s came back without its text" % name)
            continue
        notes.append((name, blob["text"]))
    tasks = load(notes)
    # Tasks an open pull request already changes are not taken again (the board's --skip).
    prs = repo.get("pullRequests") or {}
    changed = set()
    on_file = {}                                   # a path -> the numbers of the open PRs that change it
    if (prs.get("pageInfo") or {}).get("hasNextPage"):
        res["findings"].append("scan error: more than 100 open pull requests; the skip list may be incomplete")
    for pr in prs.get("nodes") or []:
        files = pr.get("files") or {}
        if (files.get("pageInfo") or {}).get("hasNextPage"):
            res["findings"].append("scan error: open pull request #%s lists more than 100 files; the skip list may be incomplete" % pr.get("number"))
        changed |= {f.get("path") for f in files.get("nodes") or []}
        for f in files.get("nodes") or []:
            on_file.setdefault(f.get("path"), set()).add(pr.get("number"))
    skip = {label for label, fm in tasks if fm["file"] in changed}
    n = minutes(iso(t)[:16] + "Z")
    for project, cfg in projects.items():
        rows = ready(tasks, project, skip)
        res["lists"][project] = [label for label, _ in rows]
        claims = doing(tasks, project)
        # a task whose claim pull request is still open is in flight too: counting it keeps the next task from being
        # announced while it is claimed (measured 2026-11-29: two tasks doing at once under a cap of 1)
        opening = [label for label, fm in tasks if fm.get("state") == "ready" and fm.get("pickup", "").strip() == project
                   and label in skip]
        room = len(claims) + len(opening) < cap_of(cfg)
        for label, fm in tasks:                    # a claim PR that sits as a green draft or red is repaired too
            if label in opening and repair_note(on_file.get(fm["file"], ()), label, n, res) == "repair":
                res["steps"].append((project, label, "repair"))
        if claims:
            res["capped"][project] = [label for label, _ in claims]
            for label, fm in claims:
                since = fm.get("doing-since", "").strip()
                m = minutes(since)
                if m is None:
                    res["findings"].append("stale: %s (%s) is doing with no valid doing-since%s" % (label, project, RESET_HINT))
                    res["stale"].append((project, label))
                    continue
                if n - m > STALE_AGE.total_seconds() // 60:
                    res["findings"].append("stale: %s (%s) has been doing since %s%s" % (label, project, since, RESET_HINT))
                    res["stale"].append((project, label))
                elif fm["file"] in changed:
                    # its close (or a reset) PR is open: waiting, unless that PR sits as a green draft or red
                    if repair_note(on_file.get(fm["file"], ()), label, n, res) == "repair":
                        res["steps"].append((project, label, "repair"))
                elif fm["file"] not in changed:
                    q = '"%s" in:body is:pr user:%s author:%s' % (WORK_LINE % label, OWNER, OWNER)
                    try:
                        found = ((gh.graphql(WORK_PRS, {"q": q}).get("search") or {}).get("nodes")) or []
                    except ScanError as e:
                        res["findings"].append("scan error: work pull requests of %s: %s" % (label, e))
                        res["held"].append(project)    # its step is unknown: no ring and no ack this run
                        continue
                    step = work_step(found, label)
                    if step == "wait":
                        step = repair_step(q, label, n, res)
                    if step == "close" and mode == "run":
                        step = gate_step(gh, project, label, fm, res["main"], res, GATE_IN)
                    if step in ("work", "close") and watching() and n - m > WATCH_CLAIM_AGE.total_seconds() // 60:
                        res["findings"].append("watch: %s (%s) is doing and no open pull request touches its task note" % (label, project))
                    if step != "wait":
                        res["steps"].append((project, label, step))
        if claims and not (room and rows):
            continue
        if mode == "run" and not isinstance(cfg.get("number"), int):
            res["findings"].append("scan error: %s has no standing pull request in pickup.json, so nothing can be posted" % project)
        if rows and room:
            res["announce"].append((project, rows[0][0]))
    live = {"%s %s" % (p, l) for p, ls in res["capped"].items() for l in ls}
    res["gate"] = {k: v for k, v in res["gate"].items() if k in live}    # a task no longer doing loses its gate count
    res["findings"] = sorted(set(res["findings"]))
    res["stale"] = sorted(set(res["stale"]))
    return res


# --- Report, memory and the wake -------------------------------------------------------------------------------

def key(project, label):
    return "ready %s %s" % (project, label)


def parse(s):
    try:
        return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    except (TypeError, ValueError):
        return None


def minutes_since(last, t):
    """Whole minutes from the time `last` (an iso string) to t, both cut to the minute so a run's seconds don't matter."""
    a = parse(last)
    if a is None:
        return None
    cut = lambda x: x.replace(second=0, microsecond=0)
    return int((cut(t) - cut(a)).total_seconds() // 60)


def stale_key(project, label):
    return "stale %s %s" % (project, label)


def post_stale(project, label):
    """The stale wake: one fixed comment on the standing pull request. Returns pickup-note's exit code."""
    return subprocess.run([os.path.join(LIBEXEC, "pickup-note.sh"), "post-stale", project, label]).returncode


def post_ready(project, label):
    """The wake: one fixed comment on the project's standing pull request. Returns pickup-note's exit code."""
    return subprocess.run([os.path.join(LIBEXEC, "pickup-note.sh"), "post", project, label]).returncode


def post_findings(count):
    """Findings go to the checkpoint's own pull request through checkpoint-note, as checkpoint-scan's do."""
    return subprocess.run([os.path.join(LIBEXEC, "checkpoint-note.sh"), "post", str(min(count, MAX_POST))]).returncode


def ntfy_findings(count):
    """GitHub has refused the findings post twice in a row: the same count line goes out through ntfy-note (c1's ntfy,
    publish only token). A wrapper that is missing or fails is a returned code, never a crash."""
    try:
        return subprocess.run([os.path.join(LIBEXEC, "ntfy-note.sh"), "post", str(min(count, MAX_POST))]).returncode
    except OSError:
        return 127


def hub(args):
    """The hub dispatcher's wake (hub-fire.py, its own rows and mode; off unless hub-fire.json turns it on). Its outcome
    is printed and never changes the scan's own posts or exit code; a missing or failing hub-fire is a printed line only."""
    path = os.path.join(LIBEXEC, "hub-fire.py")
    if not os.path.exists(path):
        return
    try:
        out = subprocess.run([path] + args, capture_output=True, text=True, timeout=120)
        for line in (out.stdout + out.stderr).splitlines():
            print(line)
    except (OSError, subprocess.SubprocessError) as e:
        print("pickup-scan: hub-fire did not run (%s)" % type(e).__name__)


def run(mode):
    state_dir = os.path.join(WORK, "state")
    os.makedirs(state_dir, exist_ok=True)
    lock = open(os.path.join(state_dir, "pickup-scan.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("pickup-scan: another run is going")
        return 0
    t = now()
    statef = os.path.join(state_dir, "pickup-scan.json")
    try:
        last = json.load(open(statef))
    except (OSError, ValueError):
        last = {}
    GATE_IN.clear()
    if isinstance(last.get("gate"), dict):
        GATE_IN.update(last["gate"])
    try:
        res = scan(t, mode)
    except Exception as e:  # any other fault is a finding too, named by its type only (its text may hold data)
        res = {"main": "", "lists": {}, "capped": {}, "announce": [], "stale": [], "steps": [], "held": [], "gate": GATE_IN,
               "findings": ["scan crashed: %s" % type(e).__name__]}
    known = set(last.get("known", []))
    old = last.get("posts") if isinstance(last.get("posts"), dict) else {}
    fails = last.get("post_fails") if isinstance(last.get("post_fails"), int) and last.get("post_fails") >= 0 else 0
    ntfy_sent = last.get("ntfy_sent") is True
    announce = [(p, l, key(p, l)) for p, l in res["announce"]]
    # What each announcement still announced has had posted: {key: {first, last, count}}. A known key with no entry
    # (written before this memory existed) counts as posted once, now.
    posts_now = {}
    for p, l, k in announce:
        e = old.get(k)
        if k in known and not (isinstance(e, dict) and parse(e.get("last")) and isinstance(e.get("count"), int)):
            e = {"first": iso(t), "last": iso(t), "count": 1}
        if k in known:
            posts_now[k] = e
    again, label_of = [], {k: (p, l) for p, l, k in announce}
    for k, e in posts_now.items():
        if minutes_since(e["last"], t) < REANNOUNCE_AGE.total_seconds() // 60:
            continue
        p, l = label_of[k]
        if e["count"] < REANNOUNCE_POSTS:
            again.append((p, l))
        else:
            res["findings"].append("unclaimed: %s (%s) announced %d times with no claim" % (l, p, REANNOUNCE_POSTS))
    res["findings"] = sorted(set(res["findings"]))
    new_ready = [(p, l) for p, l, k in announce if k not in known]
    stale = [(p, l, stale_key(p, l)) for p, l in res["stale"]]
    new_stale = [(p, l) for p, l, k in stale if k not in known]
    new_other = [f for f in res["findings"] if f not in known]
    print("pickup-scan: %s at %s, board main %s" % (mode, iso(t), res["main"][:7] or "not read"))
    for project in sorted(res["lists"]):
        print("list %s: %s" % (project, " ".join(res["lists"][project]) or "none"))
        if project in res["capped"]:
            print("capped %s: %s doing" % (project, " ".join(res["capped"][project])))
    posted = set()
    for p, l, k in announce:
        text = "pickup: %s is ready for %s" % (l, p)
        if (p, l) in again:
            print("again: %s (post %d of %d)" % (text, posts_now[k]["count"] + 1, REANNOUNCE_POSTS))
        else:
            print(("new: " if (p, l) in new_ready else "ready: ") + text)
    for p, l, k in stale:
        print(("new: " if (p, l) in new_stale else "stale: ") + "pickup: %s is stale for %s" % (l, p))
    for f in res["findings"]:
        print(("new: " if f in new_other else "finding: ") + f)
    if mode == "dry-run":
        wake = "dry-run: nothing posted"
        if new_ready or again or new_stale or new_other:
            wake += "; a run would post %d announcement(s) and %d finding(s)" % (len(new_ready) + len(again) + len(new_stale), len(new_other))
    else:
        wake = "nothing new"
        bits = []
        for p, l in new_ready + again:
            k = key(p, l)
            rc = post_ready(p, l)
            if rc == 0:
                posted.add(k)
                if (p, l) in again:
                    e = posts_now[k]
                    posts_now[k] = {"first": e["first"], "last": iso(t), "count": e["count"] + 1}
                    bits.append("posted %s for %s again (post %d of %d)" % (l, p, e["count"] + 1, REANNOUNCE_POSTS))
                else:
                    posts_now[k] = {"first": iso(t), "last": iso(t), "count": 1}
                    bits.append("posted %s for %s" % (l, p))
            else:
                bits.append("pickup-note failed for %s (rc %d); the next run tries again" % (l, rc))
        for p, l in new_stale:
            rc = post_stale(p, l)
            if rc == 0:
                posted.add(stale_key(p, l))
                bits.append("posted stale %s for %s" % (l, p))
            else:
                bits.append("pickup-note failed for stale %s (rc %d); the next run tries again" % (l, rc))
        if new_other:
            rc = post_findings(len(new_other))
            if rc == 0:
                posted.update(new_other)
                bits.append("posted %d finding(s)" % len(new_other))
            else:
                bits.append("checkpoint-note failed (rc %d); the next run tries again" % rc)
            fails = 0 if rc == 0 else fails + 1
            if rc == 0:
                ntfy_sent = False
            elif fails >= NTFY_AFTER and not ntfy_sent:
                nrc = ntfy_findings(len(new_other))
                if nrc == 0:
                    ntfy_sent = True
                    bits.append("sent the finding count through ntfy after %d failed posts" % fails)
                else:
                    bits.append("ntfy-note failed (rc %d); the next run tries again" % nrc)
        if bits:
            wake = "; ".join(bits)
    print("pickup-scan: wake: " + wake)
    dry = ["--dry-run"] if mode == "dry-run" else []
    rung = {}
    for p, l, _ in announce:                       # the first ready task: hub-fire decides whether to fire
        hub(["ring", p, l, "--step", "claim"] + dry)
        rung.setdefault(p, []).append(l)
    for p, l, step in res.get("steps", []):        # a doing task's next step: work or close
        print("step %s: %s %s" % (p, step, l))
        hub(["ring", p, l, "--step", step] + dry)
        rung.setdefault(p, []).append(l)
    for project in sorted(res["lists"]):           # a ring of a task that is not rung now is answered
        if (mode == "run" and project not in res.get("held", [])
                and not any(p == project for p, _ in res["stale"])):
            hub(["ack", project] + (["--keep", ",".join(sorted(set(rung[project])))] if project in rung else []))
    if mode == "run":
        known_next = sorted(k for k in [k for _, _, k in announce] + [k for _, _, k in stale] + res["findings"] if k in known or k in posted)
        posts_next = {k: posts_now[k] for k in known_next if k in posts_now}
    else:
        known_next = sorted(known)
        posts_next = old
    report = {"time": iso(t), "mode": mode, "main": res["main"], "lists": res["lists"], "capped": res["capped"],
              "findings": res["findings"], "gate": res.get("gate", {}) if mode == "run" else last.get("gate", {}), "known": known_next, "posts": posts_next, "wake": wake,
              "post_fails": fails if mode == "run" else last.get("post_fails", 0),
              "ntfy_sent": ntfy_sent if mode == "run" else last.get("ntfy_sent", False)}
    tmp = statef + ".part"
    with open(tmp, "w") as f:
        json.dump(report, f, indent=1, sort_keys=True)
        f.write("\n")
    os.replace(tmp, statef)
    subprocess.run(["logger", "-t", "pickup-scan", "%s: %d ready, %d finding(s); wake: %s"
                    % (mode, len(announce), len(res["findings"]), wake)], capture_output=True)
    return 3 if (new_ready or again or new_stale or new_other) else 0


def show():
    statef = os.path.join(WORK, "state", "pickup-scan.json")
    try:
        r = json.load(open(statef))
    except (OSError, ValueError):
        print("pickup-scan: no scan yet")
        return 0
    print("pickup-scan: last scan (%s) at %s, board main %s; wake: %s"
          % (r.get("mode"), r.get("time"), str(r.get("main", ""))[:7] or "not read", r.get("wake")))
    for project, labs in sorted((r.get("lists") or {}).items()):
        print("list %s: %s" % (project, " ".join(labs) or "none"))
    for project, labs in sorted((r.get("capped") or {}).items()):
        print("capped %s: %s doing" % (project, " ".join(labs)))
    for f in r.get("findings", []):
        print("finding: " + f)
    return 0


def main(argv):
    if argv in (["run"], ["dry-run"]):
        return run(argv[0])
    if argv == ["show"]:
        return show()
    print("usage: pickup-scan dry-run | run | show", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
