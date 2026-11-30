#!/usr/bin/env bash
# The box's pickup scan (hosts/ansible/roles/agent_box/files/pickup-scan.py and .sh), with GitHub and the wake stubbed
# in-process and a throwaway App key, so no GitHub account is needed:
#   1. The token is asked for with the notebook alone and Contents and Pull requests read only, and revoked.
#   2. Parity: on 300 random sets of task notes, and on a hand-made one, the scan's ready list for each project is the
#      list `task_board.py next --all` prints (a copy of that script sits in pickup-oracle/), skip list included, and the
#      scan's stale claims are the ones `task_board.py stale --hours 3` prints for that project.
#   3. The first task of the ready list is announced; nothing is announced while a task marked for the project is
#      doing (cap 1); a claim older than 3 hours, or with no doing-since, is a finding; exactly 3 hours is not.
#   4. A task an open pull request changes is left out; a list cut off at 100 files or pull requests is a finding.
#   5. dry-run prints what it would post, posts nothing and leaves the memory alone, so the next run announces it.
#   6. run posts an announcement once; a label that stays posts nothing; a new first label posts; one that drops out
#      and comes back posts again; a failed post is tried again; findings go through checkpoint-note once.
#   7. A scan that cannot run (GitHub error, no settings, a note without text, no task folder) is a finding, and so is
#      a crash, named by its type only. In run mode a project with no standing pull request number is a finding too;
#      in dry-run it is not.
#   8. `show` prints the last report; a second run while one is going does nothing.
#   9. The wrapper passes dry-run, run and show only; the sessions' sudo line has dry-run and show only, pickup-note's
#      has log only, and the runner user's has none; the role installs the scripts, the settings file, the service
#      (SuccessExitStatus=3, mode from agent_box_pickup_mode, run for agent-notebook since 2026-11-19) and a timer every 10 minutes.
#  12. An announcement nobody claims is posted again 30 minutes after its last post (to the minute), at most 3 posts in
#      all; 30 minutes after the third the scan adds the finding `unclaimed: TASK-NNNN (<project>) announced 3 times with
#      no claim` and posts nothing more; a claim or a different first task resets the count; dry-run shows the repeat
#      and changes no memory; a state file from before this memory counts as one post, now. A stale claim's finding ends
#      `; reset it to ready by a PR`.
#  13. A stale `doing` claim (over 3 hours, or no valid doing-since) also posts `pickup-note post-stale <project> <label>`
#      once: its own memory key, never repeated while it stays, posted again after it drops out and returns; a claim
#      of exactly 3 hours does not; dry-run posts nothing and keeps no memory; a failed wake is tried again.
#  10. The oracle's copies still have the hashes the pickup-oracle README records.
#  11. Read-only and no model: the scan names no write call to GitHub except revoking its own token, and no model.
# Usage: .github/hosts-check/tests/test_pickup_scan.sh   (needs python3, openssl, PyYAML, Jinja2)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/agent_box
files=$role/files
oracle=$root/.github/hosts-check/tests/pickup-oracle
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

openssl genrsa -out "$t/github-app.pem" 2048 2>/dev/null

cat > "$t/harness.py" <<'PY'
import contextlib, datetime, importlib.util, io, json, os, random, shutil, subprocess, sys

src, tmp, oracle, case = sys.argv[1:5]
sys.dont_write_bytecode = True
T = datetime.datetime(2026, 11, 19, 12, 0, 0, tzinfo=datetime.timezone.utc)
TASKS = "01-notes/01t-tasks"


def fresh(name):
    spec = importlib.util.spec_from_file_location("scan", src)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    m.KEYS, m.WORK = tmp, os.path.join(tmp, "work_" + name)
    os.makedirs(m.WORK, exist_ok=True)
    m.now = lambda: T
    return m


def ago(**kw):
    return (T - datetime.timedelta(**kw)).strftime("%Y-%m-%dT%H:%MZ")


def note(label, state="ready", project="agent-notebook", pickup="agent-notebook", done_when='"a test passes"', extra=(), type_="task"):
    lines = ["---", "type: " + type_]
    if label:
        lines.append("label: " + label)
    lines += ["title: \"%s: x\"" % label, "project: " + project, "state: " + state]
    if pickup:
        lines.append("pickup: " + pickup)
    if done_when is not None:
        lines.append("done-when: " + done_when)
    lines += list(extra) + ["---", "# body", ""]
    return "\n".join(lines)


def settings(m, projects):
    json.dump({"projects": projects}, open(os.path.join(m.WORK, "pickup.json"), "w"))


def data(notes, prs=(), oid="abcdef1234567890", cut=(), extra=True, files_more=(), prs_more=False):
    entries = []
    for name, text in notes:
        entries.append({"name": name, "type": "blob", "object": {"text": None if name in cut else text, "isTruncated": False}})
    if extra:
        entries.append({"name": "01t-tasks.md", "type": "blob", "object": {"text": "---\ntype: hub\n---\n# Tasks\n", "isTruncated": False}})
        entries.append({"name": "sub", "type": "tree", "object": {}})
    nodes = [{"number": n, "files": {"pageInfo": {"hasNextPage": n in files_more}, "nodes": [{"path": p} for p in paths]}} for n, paths in prs]
    return {"repository": {"defaultBranchRef": {"target": {"oid": oid, "file": {"object": {"entries": entries}}}},
                           "pullRequests": {"pageInfo": {"hasNextPage": prs_more}, "nodes": nodes}}}


class FakeGH:
    answer = None
    fail = False
    watch = None
    watch_fail = False
    calls = []
    prs = {}        # label: [pull request nodes] the work search returns
    search_fail = False
    repair_fail = False
    token = "fake-token"
    by_number = {}

    def __init__(self, checks=False):
        FakeGH.calls.append("open+checks" if checks else "open")

    def graphql(self, q, v):
        if "k" in v:            # one pull request by number (a claim or close PR on the task note), Checks token only
            FakeGH.calls.append(("repair-num", v["k"]))
            if FakeGH.repair_fail:
                raise m.ScanError("GitHub's GraphQL API returned 403 with errors")
            return {"repository": {"pullRequest": FakeGH.by_number.get(v["k"])}}
        if "q" in v:            # the work pull request search for a doing task
            label = v["q"].split('"')[1].split(": ")[1]
            assert v == {"q": '"Notebook-Work: %s" in:body is:pr user:jonhill90 author:jonhill90' % label}, v
            if "statusCheckRollup" in q:        # the repair search: only through a Checks token (GitHub(checks=True))
                FakeGH.calls.append(("repair-search", label))
                if FakeGH.repair_fail:
                    raise m.ScanError("GitHub's GraphQL API returned 403 with errors")
                return {"search": {"nodes": FakeGH.prs.get(label, [])}}
            FakeGH.calls.append(("search", label))
            if FakeGH.search_fail:
                raise m.ScanError("GitHub's GraphQL API returned 502")
            return {"search": {"nodes": [{k: x for k, x in pr.items() if k not in ("commits", "isDraft")} for pr in FakeGH.prs.get(label, [])]}}
        FakeGH.calls.append(("graphql", v))
        if "p" not in v:
            assert v == {"o": "jonhill90", "n": "agent-notebook"}, v
            if FakeGH.watch_fail:
                raise m.ScanError("GitHub's GraphQL API returned 403 with errors")
            return FakeGH.watch
        assert v == {"o": "jonhill90", "n": "agent-notebook", "p": TASKS}, v
        if FakeGH.fail:
            raise m.ScanError("GitHub's GraphQL API returned 502")
        a = FakeGH.answer
        return a() if callable(a) else a

    def close(self):
        FakeGH.calls.append("close")


def setup(name, projects=None):
    global m
    m = fresh(name)
    FakeGH.answer, FakeGH.fail, FakeGH.calls, FakeGH.prs = None, False, [], {}
    FakeGH.watch, FakeGH.watch_fail, FakeGH.search_fail, FakeGH.repair_fail = None, False, False, False
    FakeGH.by_number = {}
    m.GitHub = FakeGH
    settings(m, projects if projects is not None else {"agent-notebook": {"repo": "agent-notebook", "number": 7}})
    posts = []
    m.post_ready = lambda p, l: posts.append(("ready", p, l)) or 0
    m.post_findings = lambda n: posts.append(("findings", n)) or 0
    m.post_stale = lambda p, l: posts.append(("stale", p, l)) or 0
    return posts


def run(mode):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = m.run(mode)
    return rc, out.getvalue()


results = []


def check(n, text, fn):
    try:
        fn()
        results.append("ok   %s. %s" % (n, text))
    except Exception as e:  # noqa: BLE001
        results.append("FAIL %s. %s [%s: %s]" % (n, text, type(e).__name__, e))


# ---- 1 token
def c1():
    mm = fresh("token")
    seen = []

    def http(method, url, bearer, body=None):
        seen.append((method, url, bearer, body))
        if url.endswith("/installation") and method == "GET":
            return 200, {"id": 42}
        if url.endswith("/access_tokens"):
            return 201, {"token": "ghs_SECRETTOKEN"}
        return 204, None
    mm.http = http
    json.dump({"github_app_id": 1}, open(os.path.join(mm.WORK, "ci-runner.json"), "w"))
    g = mm.GitHub()
    g.close()
    tok = [s for s in seen if s[1].endswith("/access_tokens")][0]
    assert seen[0][1] == "https://api.github.com/repos/jonhill90/agent-notebook/installation", seen[0]
    assert tok[3] == {"repositories": ["agent-notebook"], "permissions": {"contents": "read", "pull_requests": "read"}}, tok[3]
    assert seen[0][2].count(".") == 2 and seen[0][2] != "ghs_SECRETTOKEN"
    assert seen[-1][:3] == ("DELETE", "https://api.github.com/installation/token", "ghs_SECRETTOKEN"), seen[-1]
    assert [s[0] for s in seen if s[0] not in ("GET", "POST", "DELETE")] == []


# ---- 2 parity
sys.path.insert(0, oracle)
import task_board  # noqa: E402  (the copy of the notebook's script)


def oracle_next(root, project, skip):
    cmd = [sys.executable, "-I", os.path.join(oracle, "task_board.py"), "next", "--project", project, "--all"]
    if skip:
        cmd += ["--skip", ",".join(sorted(skip))]
    r = subprocess.run(cmd + [root], capture_output=True, text=True)
    assert r.returncode in (0, 3), (r.returncode, r.stderr)
    return [l.split("\t")[0] for l in r.stdout.splitlines()]


def oracle_stale(root, project):
    r = subprocess.run([sys.executable, "-I", os.path.join(oracle, "task_board.py"), "stale", "--now", T.strftime("%Y-%m-%dT%H:%MZ"),
                        "--hours", "3", root], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    rows = {l.split("\t")[0] for l in r.stdout.splitlines()}
    return sorted(l for l, fm in task_board.load(root) if l in rows and fm.get("pickup", "").strip() == project
                  and fm.get("state") == "doing")


def random_store(rng, n):
    labels = ["TASK-%04d" % (i + 1) for i in range(n)]
    notes = []
    for i in range(n):
        label = labels[i]
        extra = []
        r = rng.random()
        if r < 0.25:
            extra.append("waits-on: [%s]" % ", ".join(rng.sample(labels + ["TASK-9999"], rng.randint(1, 3))))
        elif r < 0.35:
            extra.append("waits-on: %s" % rng.choice(labels))
        elif r < 0.4:
            extra.append("waits-on: []")
        po = rng.random()
        if po < 0.4:
            extra.append("plan-order: %s" % rng.choice(["10", "20", "30", "5", "-3", "abc", "7"]))
        if rng.random() < 0.1:
            extra.append('jon-action: "tap the card"')
        if rng.random() < 0.05:
            extra.append("jon-action:")
        state = rng.choice(["ready", "ready", "ready", "doing", "done", "done", "blocked", "idea"])
        if state == "doing":
            extra.append("doing-since: %s" % rng.choice([ago(hours=1), ago(hours=3), ago(hours=3, minutes=1), ago(hours=9), "soon", "2026-13-40T99:99Z"]))
        pickup = rng.choice(["agent-notebook", "agent-notebook", "central-hub", "central-hub", "", "hill90-app"])
        dw = rng.choice(['"a test passes"'] * 6 + ["a test passes", '""', None, "   "])
        type_ = "task" if rng.random() > 0.05 else "idea"
        lab = label if rng.random() > 0.05 else ""
        text = note(lab, state=state, pickup=pickup, done_when=dw, extra=extra, type_=type_)
        if not lab:
            text = text.replace("title: \": x\"", "title: \"unlabelled\"")
        notes.append(("%016d.md" % (i + 1), text))
    notes.append(("9999999999999999.md", "no front matter here\n"))
    return notes


def c2():
    rng = random.Random(20261119)
    compared = ready_seen = stale_seen = 0
    for k in range(300):
        notes = random_store(rng, rng.randint(2, 30))
        root = os.path.join(tmp, "store%d" % k)
        os.makedirs(os.path.join(root, TASKS))
        for name, text in notes:
            open(os.path.join(root, TASKS, name), "w").write(text)
        setup("par%d" % k, {"agent-notebook": {"repo": "agent-notebook", "number": 7}, "central-hub": {"repo": "central-hub"}})
        # the labels an open pull request's files give (the board's --skip), by the oracle's own reading; a note with no
        # label is left out of the pull requests, because the board's --skip takes only TASK-NNNN labels
        by_file = {fm["file"]: label for label, fm in task_board.load(root)}
        files = [f.split("/")[-1] for f, l in by_file.items() if l.startswith("TASK-")]
        prs = [(100 + j, [TASKS + "/" + rng.choice(files)] + ["README.md"]) for j in range(rng.randint(0, 3))] if files else []
        FakeGH.answer = data(notes, prs)
        skip = {by_file[p] for _, paths in prs for p in paths if p in by_file}
        res = m.scan(T, "dry-run")
        for project in ("agent-notebook", "central-hub"):
            want = oracle_next(root, project, skip)
            got = res["lists"][project]
            assert got == want, "store %d %s: scan %s, task_board %s" % (k, project, got, want)
            compared += 1
            ready_seen += len(want)
            ws = oracle_stale(root, project)
            gs = sorted(f.split()[1] for f in res["findings"] if f.startswith("stale: ") and "(%s)" % project in f and "has been doing since" in f)
            assert gs == ws, "store %d %s: stale scan %s, task_board %s" % (k, project, gs, ws)
            stale_seen += len(ws)
            # what task_board.py stale skips (a doing-since it can't read) is a finding of its own in the scan
            nov = sorted({l for l, fm in task_board.load(root) if fm.get("state") == "doing" and fm.get("pickup", "").strip() == project
                          and task_board.minutes(fm.get("doing-since", "").strip()) is None})
            gn = sorted({f.split()[1] for f in res["findings"] if f.startswith("stale: ") and "no valid doing-since" in f and "(%s)" % project in f})
            assert gn == nov, "store %d %s: no-since scan %s, task_board %s" % (k, project, gn, nov)
    assert compared == 600 and ready_seen > 300 and stale_seen > 20, (compared, ready_seen, stale_seen)
    print("      parity: %d lists compared, %d ready entries, %d stale claims" % (compared, ready_seen, stale_seen), file=sys.stderr)


# ---- 3 announce, cap, stale
def board(*specs):
    return [("%016d.md" % (i + 1), s) for i, s in enumerate(specs)]


def c3():
    posts = setup("ann")
    FakeGH.answer = data(board(
        note("TASK-0010", extra=["plan-order: 20"]),
        note("TASK-0011", extra=["plan-order: 10"]),
        note("TASK-0012"),
        note("TASK-0013", extra=["waits-on: [TASK-0012]"]),             # waits on an open task
        note("TASK-0014", pickup="central-hub", project="central-hub"),  # another project's
    ))
    rc, out = run("run")
    assert rc == 3 and posts == [("ready", "agent-notebook", "TASK-0011")], (rc, posts)
    assert "list agent-notebook: TASK-0011 TASK-0010 TASK-0012\n" in out and "new: pickup: TASK-0011 is ready for agent-notebook\n" in out, out
    assert "board main abcdef1" in out and "TASK-0014" not in out, out
    # cap 1: a task in doing for the project stops the announcement; the list is still printed
    posts = setup("cap")
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=1)])))
    rc, out = run("run")
    assert rc == 0 and posts == [] and "capped agent-notebook: TASK-0011 doing" in out and "list agent-notebook: TASK-0010" in out, (rc, posts, out)
    # a doing task with no pickup mark is not the project's claim
    posts = setup("cap2")
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", pickup=None)))
    rc, out = run("run")
    assert posts == [("ready", "agent-notebook", "TASK-0010")], posts
    # stale: more than 3 hours, none, and exactly 3 hours
    for since, finding in ((ago(hours=3, minutes=1), "stale: TASK-0011 (agent-notebook) has been doing since %s" % ago(hours=3, minutes=1)),
                           (None, "stale: TASK-0011 (agent-notebook) is doing with no valid doing-since"),
                           (ago(hours=3), None)):
        posts = setup("stale" + str(since)[-5:])
        FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", extra=["doing-since: " + since] if since else [])))
        rc, out = run("run")
        if finding:
            assert ("finding: " + finding + "; reset it to ready by a PR\n" in out or "new: " + finding + "; reset it to ready by a PR\n" in out), out
            assert ("finding: " + finding in out or "new: " + finding in out) and posts == [("stale", "agent-notebook", "TASK-0011"), ("findings", 1)] and rc == 3, (posts, out)
            assert "new: pickup: TASK-0011 is stale for agent-notebook\n" in out, out
        else:
            assert "stale" not in out and posts == [] and rc == 0, (posts, out)


def c3b():
    # two notes with one label (a fault the notebook's own checks refuse) must not crash the scan
    posts = setup("dup")
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0010"), note("TASK-0011")))
    rc, out = run("run")
    assert "scan crashed" not in out and posts == [("ready", "agent-notebook", "TASK-0010")], (posts, out)
    assert "list agent-notebook: TASK-0010 TASK-0010 TASK-0011\n" in out, out


# ---- 4 pull request skip
def c4():
    posts = setup("skip")
    notes = board(note("TASK-0010"), note("TASK-0011"))
    FakeGH.answer = data(notes, prs=[(5, [TASKS + "/" + notes[0][0], "README.md"])])
    rc, out = run("run")
    # under the default cap of 1 a task whose claim pull request is open is in flight: the next task is not announced
    assert posts == [] and "list agent-notebook: TASK-0011\n" in out, (posts, out)
    posts = setup("skip2", {"agent-notebook": {"repo": "agent-notebook", "number": 7, "cap": 2}})
    FakeGH.answer = data(notes, prs=[(5, [TASKS + "/" + notes[0][0], "README.md"])])
    rc, out = run("run")
    assert posts == [("ready", "agent-notebook", "TASK-0011")], (posts, out)
    posts = setup("skipmore")
    FakeGH.answer = data(notes, prs=[(5, [])], files_more=(5,))
    rc, out = run("run")
    assert "scan error: open pull request #5 lists more than 100 files; the skip list may be incomplete" in out and ("findings", 1) in posts, (posts, out)
    posts = setup("prmore")
    FakeGH.answer = data(notes, prs=[], prs_more=True)
    rc, out = run("run")
    assert "scan error: more than 100 open pull requests" in out and ("findings", 1) in posts, (posts, out)


# ---- 18 the cap: how many tasks a project may have in flight
def c18():
    def scan_cap(name, cfg, tasks, prs=()):
        posts = setup(name, {"agent-notebook": dict({"repo": "agent-notebook", "number": 7}, **cfg)})
        rings = []
        m.hub = lambda args: rings.append(tuple(args))
        notes = board(*tasks)
        FakeGH.prs = {t: [] for t in ("TASK-0011", "TASK-0012", "TASK-0013")}
        FakeGH.answer = data(notes, prs=list(prs))
        run("run")
        return posts, rings
    doing1 = lambda lab: note(lab, state="doing", extra=["doing-since: " + ago(hours=1)])
    # cap 3: one doing task, a ready task: the ready one is announced and rung for its claim, the doing one for its work
    posts, rings = scan_cap("cap3a", {"cap": 3}, [note("TASK-0010"), doing1("TASK-0011")])
    assert posts == [("ready", "agent-notebook", "TASK-0010")], posts
    assert ("ring", "agent-notebook", "TASK-0010", "--step", "claim") in rings and ("ring", "agent-notebook", "TASK-0011", "--step", "work") in rings, rings
    assert rings[-1] == ("ack", "agent-notebook", "--keep", "TASK-0010,TASK-0011"), rings
    # cap 3: three tasks doing: nothing more is announced
    posts, rings = scan_cap("cap3b", {"cap": 3}, [note("TASK-0010"), doing1("TASK-0011"), doing1("TASK-0012"), doing1("TASK-0013")])
    assert posts == [] and not any(r[2] == "TASK-0010" for r in rings if r[0] == "ring"), (posts, rings)
    # the cap default is 1, and a value that is not a whole number from 1 to 5 reads as 1
    for name, cap in (("capnone", None), ("capstr", "3"), ("capbool", True), ("cap0", 0), ("cap9", 9)):
        posts, _ = scan_cap(name, {} if cap is None else {"cap": cap}, [note("TASK-0010"), doing1("TASK-0011")])
        assert posts == [], (name, posts)
    assert m.cap_of({"cap": 5}) == 5 and m.cap_of({"cap": 2}) == 2 and m.cap_of({}) == 1


# ---- 5 dry-run
def c5():
    posts = setup("dry")
    FakeGH.answer = data(board(note("TASK-0010")))
    rc, out = run("dry-run")
    assert rc == 3 and posts == [] and "dry-run at 2026-11-19T12:00:00Z" in out, (rc, posts, out)
    assert "new: pickup: TASK-0010 is ready for agent-notebook\n" in out and "wake: dry-run: nothing posted; a run would post 1 announcement(s) and 0 finding(s)" in out, out
    rep = json.load(open(os.path.join(m.WORK, "state", "pickup-scan.json")))
    assert rep["known"] == [] and rep["mode"] == "dry-run" and rep["lists"] == {"agent-notebook": ["TASK-0010"]}, rep
    rc, out = run("dry-run")                    # a second dry-run says the same, so dry-run is not a memory
    assert rc == 3 and posts == [], (rc, posts)
    rc, out = run("run")                        # the first run after it still announces everything ready
    assert rc == 3 and posts == [("ready", "agent-notebook", "TASK-0010")], posts
    rc, out = run("dry-run")                    # and a dry-run after a run leaves what the run remembered
    rep = json.load(open(os.path.join(m.WORK, "state", "pickup-scan.json")))
    assert rc == 0 and rep["known"] == ["ready agent-notebook TASK-0010"] and posts == [("ready", "agent-notebook", "TASK-0010")], (rc, rep, posts)
    assert "ready: pickup: TASK-0010 is ready for agent-notebook" in out and "new:" not in out, out


# ---- 6 dedupe
def c6():
    posts = setup("dedupe")
    A, B = note("TASK-0010", extra=["plan-order: 1"]), note("TASK-0011", extra=["plan-order: 2"])
    FakeGH.answer = data(board(A, B))
    r = [run("run") for _ in range(2)]
    assert [x[0] for x in r] == [3, 0] and posts == [("ready", "agent-notebook", "TASK-0010")], (r, posts)
    assert r[1][1].strip().endswith("wake: nothing new"), r[1][1]
    # A is claimed: nothing is announced while it is doing; B is not announced either (cap 1)
    FakeGH.answer = data(board(note("TASK-0010", state="doing", extra=["plan-order: 1", "doing-since: " + ago(minutes=5)]), B))
    rc, out = run("run")
    assert rc == 0 and len(posts) == 1, (rc, posts)
    # A is done: B is the new first task and posts once
    FakeGH.answer = data(board(note("TASK-0010", state="done"), B))
    rc, out = run("run")
    assert rc == 3 and posts[-1] == ("ready", "agent-notebook", "TASK-0011") and len(posts) == 2, posts
    rc, out = run("run")
    assert rc == 0 and len(posts) == 2
    # A comes back as the first ready task: it posts again, because it had dropped out of the set
    FakeGH.answer = data(board(A, B))
    rc, out = run("run")
    assert posts[-1] == ("ready", "agent-notebook", "TASK-0010") and len(posts) == 3, posts
    # a failed post is tried again next run
    posts = setup("retry")
    FakeGH.answer = data(board(A))
    m.post_ready = lambda p, l: posts.append(("failed", p, l)) or 1
    rc, out = run("run")
    assert rc == 3 and "pickup-note failed for TASK-0010 (rc 1); the next run tries again" in out, out
    m.post_ready = lambda p, l: posts.append(("ready", p, l)) or 0
    rc, out = run("run")
    rc2, out2 = run("run")
    assert posts == [("failed", "agent-notebook", "TASK-0010"), ("ready", "agent-notebook", "TASK-0010")] and rc2 == 0, (posts, rc2)
    # findings: one post of the count of new ones, none for a repeat; a failed one is tried again
    posts = setup("finds")
    FakeGH.answer = data(board(A, note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=5)]),
                               note("TASK-0012", state="doing", extra=["doing-since: " + ago(hours=6)])))
    m.post_findings = lambda n: posts.append(("findings", n)) or 1
    rc, out = run("run")
    S = [("stale", "agent-notebook", "TASK-0011"), ("stale", "agent-notebook", "TASK-0012")]
    assert rc == 3 and posts == S + [("findings", 2)] and "checkpoint-note failed (rc 1)" in out, (rc, posts, out)
    m.post_findings = lambda n: posts.append(("findings", n)) or 0
    run("run")
    rc, out = run("run")
    assert posts == S + [("findings", 2), ("findings", 2)] and rc == 0, posts
    # a text with no age or run time in it: the same finding at 12:00 and 13:00 reads the same
    t1 = out
    m.now = lambda: T + datetime.timedelta(hours=1)
    FakeGH.answer = data(board(A, note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=5)]),
                               note("TASK-0012", state="doing", extra=["doing-since: " + ago(hours=6)])))
    rc, out = run("run")
    assert rc == 0 and posts == S + [("findings", 2), ("findings", 2)], (rc, posts)


# ---- 12 re-announce
def at(minutes):
    m.now = lambda: T + datetime.timedelta(minutes=minutes)


def report():
    return json.load(open(os.path.join(m.WORK, "state", "pickup-scan.json")))


def c12():
    A = note("TASK-0010")
    ann = ("ready", "agent-notebook", "TASK-0010")
    unclaimed = "unclaimed: TASK-0010 (agent-notebook) announced 3 times with no claim"
    posts = setup("again")
    FakeGH.answer = data(board(A))
    rc, out = run("run")                                  # 12:00 post 1
    assert rc == 3 and posts == [ann] and report()["posts"]["ready agent-notebook TASK-0010"] == {"first": "2026-11-19T12:00:00Z", "last": "2026-11-19T12:00:00Z", "count": 1}, (posts, report())
    at(29)
    rc, out = run("run")
    assert rc == 0 and posts == [ann] and "again:" not in out, (posts, out)
    # dry-run at 12:30 shows the repeat, posts nothing and leaves the memory alone
    at(30)
    before = report()["posts"]
    rc, out = run("dry-run")
    assert rc == 3 and posts == [ann] and "again: pickup: TASK-0010 is ready for agent-notebook (post 2 of 3)" in out and "a run would post 1 announcement(s)" in out, (rc, posts, out)
    assert report()["posts"] == before and report()["mode"] == "dry-run", report()
    rc, out = run("run")                                  # 12:30 post 2
    assert rc == 3 and posts == [ann, ann] and "posted TASK-0010 for agent-notebook again (post 2 of 3)" in out, (posts, out)
    assert report()["posts"]["ready agent-notebook TASK-0010"] == {"first": "2026-11-19T12:00:00Z", "last": "2026-11-19T12:30:00Z", "count": 2}, report()
    at(59)
    run("run")
    assert len(posts) == 2, posts
    at(60)
    rc, out = run("run")                                  # 13:00 post 3, no finding yet
    assert rc == 3 and posts == [ann] * 3 and "unclaimed" not in out, (posts, out)
    at(89)
    rc, out = run("run")
    assert rc == 0 and len(posts) == 3 and "unclaimed" not in out, (posts, out)
    at(90)
    rc, out = run("run")                                  # 13:30 the finding, not a fourth post
    assert rc == 3 and posts == [ann] * 3 + [("findings", 1)] and "new: " + unclaimed in out, (posts, out)
    for mins in (91, 120, 600):                           # then quiet: no fourth post, the finding does not post again
        at(mins)
        rc, out = run("run")
        assert rc == 0 and len(posts) == 4 and "finding: " + unclaimed in out and report()["posts"]["ready agent-notebook TASK-0010"]["count"] == 3, (mins, posts, out)
    # a claim resets it: nothing posts and the count is forgotten; when it is ready again it is a first post
    FakeGH.answer = data(board(note("TASK-0010", state="doing", extra=["doing-since: " + ago(minutes=-596)])))   # claimed 5 minutes before 601
    at(601)
    rc, out = run("run")
    assert rc == 0 and len(posts) == 4 and report()["posts"] == {} and "unclaimed" not in out, (posts, out, report())
    FakeGH.answer = data(board(A))
    at(602)
    rc, out = run("run")
    assert rc == 3 and posts[-1] == ann and len(posts) == 5 and report()["posts"]["ready agent-notebook TASK-0010"]["count"] == 1, (posts, report())
    # a different first task resets it too, and a failed repeat is tried again next run without counting
    posts = setup("again2")
    B = note("TASK-0011", extra=["plan-order: 5"])
    FakeGH.answer = data(board(A))
    run("run")
    at(30)
    m.post_ready = lambda p, l: posts.append(("failed", p, l)) or 1
    rc, out = run("run")
    assert rc == 3 and "pickup-note failed for TASK-0010 (rc 1); the next run tries again" in out and report()["posts"]["ready agent-notebook TASK-0010"]["count"] == 1, (out, report())
    m.post_ready = lambda p, l: posts.append(("ready", p, l)) or 0
    at(40)
    rc, out = run("run")
    assert rc == 3 and posts[-1] == ann and report()["posts"]["ready agent-notebook TASK-0010"]["count"] == 2, (posts, report())
    FakeGH.answer = data(board(A, B))
    at(41)
    run("run")
    assert posts[-1] == ("ready", "agent-notebook", "TASK-0011") and list(report()["posts"]) == ["ready agent-notebook TASK-0011"], (posts, report())
    # a state file written before this memory existed (a known key, no posts) counts as one post, now
    posts = setup("legacy")
    FakeGH.answer = data(board(A))
    os.makedirs(os.path.join(m.WORK, "state"))
    json.dump({"known": ["ready agent-notebook TASK-0010"]}, open(os.path.join(m.WORK, "state", "pickup-scan.json"), "w"))
    rc, out = run("run")
    assert rc == 0 and posts == [] and report()["posts"]["ready agent-notebook TASK-0010"]["count"] == 1, (posts, report())
    at(30)
    rc, out = run("run")
    assert rc == 3 and posts == [ann], posts


# ---- 13 stale wake
def c13():
    stale_f = lambda since: note("TASK-0011", state="doing", extra=["doing-since: " + since])
    wake = ("stale", "agent-notebook", "TASK-0011")
    posts = setup("sw")
    FakeGH.answer = data(board(note("TASK-0010"), stale_f(ago(hours=3, minutes=1))))
    rc, out = run("dry-run")                              # dry-run shows it, posts nothing, keeps no memory
    assert rc == 3 and posts == [] and "new: pickup: TASK-0011 is stale for agent-notebook\n" in out and "a run would post 1 announcement(s) and 1 finding(s)" in out, (rc, posts, out)
    assert report()["known"] == [], report()
    rc, out = run("run")                                  # run: the wake and the finding, each once
    assert rc == 3 and posts == [wake, ("findings", 1)] and "wake: posted stale TASK-0011 for agent-notebook; posted 1 finding(s)" in out, (posts, out)
    assert "stale agent-notebook TASK-0011" in report()["known"] and "ready agent-notebook TASK-0011" not in report()["known"], report()
    for mins in (10, 30, 600):                            # and never again while the claim stays stale (no repeat schedule)
        m.now = lambda mins=mins: T + datetime.timedelta(minutes=mins)
        FakeGH.answer = data(board(note("TASK-0010"), stale_f(ago(hours=3, minutes=1))))
        rc, out = run("run")
        assert rc == 0 and len(posts) == 2 and "stale: pickup: TASK-0011 is stale for agent-notebook" in out, (mins, posts, out)
    # it drops out (the claim is reset to ready, then done), then comes back stale: it posts again
    m.now = lambda: T + datetime.timedelta(minutes=700)
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011")))
    run("run")
    assert "stale agent-notebook TASK-0011" not in report()["known"], report()
    FakeGH.answer = data(board(note("TASK-0010"), stale_f(ago(hours=5))))
    n = len(posts)
    rc, out = run("run")
    assert [x for x in posts[n:] if x[0] == "stale"] == [wake], posts
    # no valid doing-since is stale too; a claim inside 3 hours, and exactly 3 hours, are not
    posts = setup("sw2")
    FakeGH.answer = data(board(note("TASK-0011", state="doing")))
    run("run")
    assert wake in posts, posts
    for since in (ago(hours=3), ago(minutes=5)):
        posts = setup("sw3" + since[-5:])
        FakeGH.answer = data(board(stale_f(since)))
        rc, out = run("run")
        assert posts == [] and "stale" not in out, (posts, out)
    # a failed wake is tried again next run, and the other post still goes
    posts = setup("sw4")
    FakeGH.answer = data(board(stale_f(ago(hours=4))))
    m.post_stale = lambda p, l: posts.append(("failed",) + (p, l)) or 1
    rc, out = run("run")
    assert rc == 3 and "pickup-note failed for stale TASK-0011 (rc 1); the next run tries again" in out and ("findings", 1) in posts, (posts, out)
    m.post_stale = lambda p, l: posts.append(("stale", p, l)) or 0
    run("run")
    rc, out = run("run")
    assert posts.count(wake) == 1 and rc == 0, posts
    # the ready key and the stale key are apart: a task that was announced ready then goes stale still posts the wake
    posts = setup("sw5")
    FakeGH.answer = data(board(note("TASK-0011")))
    run("run")
    FakeGH.answer = data(board(stale_f(ago(hours=4))))
    run("run")
    assert posts[0] == ("ready", "agent-notebook", "TASK-0011") and wake in posts, posts


# ---- 7 errors
def c7():
    base = board(note("TASK-0010"))
    posts = setup("e1")
    FakeGH.fail = True
    rc, out = run("run")
    assert rc == 3 and posts == [("findings", 1)] and "scan error: the board: GitHub's GraphQL API returned 502" in out, (rc, posts, out)
    assert FakeGH.calls[-1] == "close", FakeGH.calls
    posts = setup("e2")
    os.remove(os.path.join(m.WORK, "pickup.json"))
    rc, out = run("run")
    assert rc == 3 and posts == [("findings", 1)] and "pickup.json is missing or holds no projects" in out and "graphql" not in str(FakeGH.calls), (posts, out)
    posts = setup("e3")
    FakeGH.answer = data(base + board(note("TASK-0099"))[:0], cut=(base[0][0],))
    rc, out = run("run")
    assert "scan error: task note %s came back without its text" % base[0][0] in out and ("findings", 1) in posts, (posts, out)
    posts = setup("e4")
    FakeGH.answer = {"repository": {"defaultBranchRef": {"target": {"oid": "x", "file": None}}, "pullRequests": {"pageInfo": {}, "nodes": []}}}
    rc, out = run("run")
    assert "scan error: 01-notes/01t-tasks is not on agent-notebook's main" in out and posts == [("findings", 1)], (posts, out)
    posts = setup("e5")

    def boom():
        raise KeyError("secret-value")
    FakeGH.answer = boom
    r = [run("run") for _ in range(2)]
    assert [x[0] for x in r] == [3, 0] and posts == [("findings", 1)] and "new: scan crashed: KeyError" in r[0][1] and "secret-value" not in r[0][1], (posts, r)
    posts = setup("e6", {"Bad Name": {"repo": "x"}, "agent-notebook": {"repo": "agent-notebook", "number": 7}})
    FakeGH.answer = data(base)
    rc, out = run("run")
    assert "scan error: pickup.json names a project that is not a project name" in out and "Bad Name" not in out and ("ready", "agent-notebook", "TASK-0010") in posts, (posts, out)
    # no standing pull request number: a finding in run mode, not in dry-run, and the announcement is still tried
    posts = setup("e7", {"agent-notebook": {"repo": "agent-notebook"}})
    FakeGH.answer = data(base)
    rc, out = run("dry-run")
    assert "no standing pull request" not in out and posts == [], (posts, out)
    rc, out = run("run")
    assert "scan error: agent-notebook has no standing pull request in pickup.json, so nothing can be posted" in out and ("findings", 1) in posts, (posts, out)


# ---- 8 show and lock
def c8():
    posts = setup("show")
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        assert m.show() == 0
    assert out.getvalue() == "pickup-scan: no scan yet\n", out.getvalue()
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", pickup="central-hub", project="central-hub")))
    run("run")
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        m.show()
    s = out.getvalue()
    assert s.startswith("pickup-scan: last scan (run) at 2026-11-19T12:00:00Z, board main abcdef1; wake: posted TASK-0010 for agent-notebook") and "list agent-notebook: TASK-0010" in s, s
    import fcntl
    held = open(os.path.join(m.WORK, "state", "pickup-scan.lock"), "w")
    fcntl.flock(held, fcntl.LOCK_EX)
    n = len(posts)
    rc, out = run("run")
    assert rc == 0 and out == "pickup-scan: another run is going\n" and len(posts) == n


# ---- 11 read-only
def c11():
    text = open(src).read()
    assert text.count('http("DELETE"') == 1 and "installation/token" in text
    writes = [l for l in text.splitlines() if 'http("POST"' in l or 'http("PUT"' in l or 'http("PATCH"' in l]
    # the only POSTs: the installation token, and the GraphQL read
    assert len(writes) == 2 and any("access_tokens" in l for l in writes) and any("/graphql" in l for l in writes), writes
    assert '"contents": "read", "pull_requests": "read"' in text
    lower = text.lower()
    assert "anthropic" not in lower and "claude" not in lower and "openai" not in lower

# ---- 14 watch
def wprs(*rows, more=False):
    nodes = [{"number": n, "isDraft": d, "mergeable": mg, "commits": {"nodes": [{"commit": {"committedDate": when, "statusCheckRollup": {"state": st} if st else None}}]}}
             for n, d, mg, st, when in rows]
    return {"repository": {"pullRequests": {"pageInfo": {"hasNextPage": more}, "nodes": nodes}}}


def c14():
    claim = note("TASK-0010", state="doing", extra=["doing-since: " + ago(minutes=40)])
    file_ = "%016d.md" % 1
    # off by default: no watch query, no watch findings
    posts = setup("w0")
    FakeGH.answer = data(board(claim))
    rc, out = run("dry-run")
    assert "watch:" not in out and all(isinstance(c, str) or c[0] == "search" or "p" in c[1] for c in FakeGH.calls), out
    # on: a green clean PR over 10 minutes, a red one, a fresh green one, a draft, a conflicting one
    posts = setup("w1")
    settings(m, {"agent-notebook": {"repo": "agent-notebook", "number": 7}})
    json.dump({"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 7}}, "watch": True}, open(os.path.join(m.WORK, "pickup.json"), "w"))
    FakeGH.answer = data(board(claim))
    FakeGH.watch = wprs((11, False, "MERGEABLE", "SUCCESS", ago(minutes=20)), (12, False, "MERGEABLE", "FAILURE", ago(minutes=20)),
                        (13, False, "MERGEABLE", "SUCCESS", ago(minutes=2)), (14, True, "MERGEABLE", "SUCCESS", ago(minutes=20)),
                        (15, False, "CONFLICTING", "SUCCESS", ago(minutes=20)), (16, False, "MERGEABLE", None, ago(minutes=20)))
    rc, out = run("dry-run")
    assert "watch: pull request #11 is green and clean but still open" in out and "watch: pull request #12 has red checks" in out, out
    assert "watch: pull request #15 has a merge conflict; main needs merging into its branch" in out, out
    for n in ("#13", "#14", "#16"):
        assert "pull request " + n not in out, out
    assert "watch: TASK-0010 (agent-notebook) is doing and no open pull request touches its task note" in out, out
    # the claim is covered when an open PR touches its task note, and a fresh claim is not a finding
    posts = setup("w2")
    json.dump({"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 7}}, "watch": True}, open(os.path.join(m.WORK, "pickup.json"), "w"))
    FakeGH.answer = data(board(claim), prs=[(20, [TASKS + "/" + file_])])
    FakeGH.watch = wprs()
    rc, out = run("dry-run")
    assert "is doing and no open pull request" not in out, out
    # a claim whose open Notebook-Work pull request leaves its task note alone is covered: no false watch finding
    posts = setup("w2b")
    json.dump({"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 7}}, "watch": True}, open(os.path.join(m.WORK, "pickup.json"), "w"))
    FakeGH.answer = data(board(claim))
    FakeGH.watch = wprs()
    FakeGH.prs = {"TASK-0010": [{"number": 30, "state": "OPEN", "merged": False, "body": "Notebook-Work: TASK-0010"}]}
    rc, out = run("dry-run")
    assert "is doing and no open pull request" not in out, out
    # a watch failure is its own finding and does not stop the board scan
    posts = setup("w3")
    json.dump({"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 7}}, "watch": True}, open(os.path.join(m.WORK, "pickup.json"), "w"))
    FakeGH.answer = data(board(note("TASK-0010")))
    FakeGH.watch_fail = True
    rc, out = run("run")
    assert "scan error: watch: GitHub's GraphQL API returned 403 with errors" in out and ("ready", "agent-notebook", "TASK-0010") in posts, (posts, out)
    assert FakeGH.calls[-1] == "close", FakeGH.calls



def c15():
    # the loop's next step for a doing task that is not stale, rung through hub-fire with --step
    def scan_with(prs, extra_prs=(), repair_fail=False):
        posts = setup("step%d" % len(FakeGH.calls))
        FakeGH.repair_fail = repair_fail
        rings = []
        m.hub = lambda args: rings.append(tuple(args))
        FakeGH.prs = {"TASK-0011": prs}
        FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=1)])), prs=extra_prs)
        rc, out = run("run")
        return rings, out, posts
    body = "Did the work.\nNotebook-Work: TASK-0011\n"
    rings, out, posts = scan_with([])
    assert rings == [("ring", "agent-notebook", "TASK-0011", "--step", "work"), ("ack", "agent-notebook", "--keep", "TASK-0011")] and posts == [], (rings, out)
    assert "step agent-notebook: work TASK-0011\n" in out, out
    assert ("search", "TASK-0011") in FakeGH.calls, FakeGH.calls
    rings, out, _ = scan_with([{"number": 5, "state": "MERGED", "merged": True, "body": body}])
    assert rings == [("ring", "agent-notebook", "TASK-0011", "--step", "close"), ("ack", "agent-notebook", "--keep", "TASK-0011")], rings
    # an open work pull request is waiting: nothing is rung, the open ring is answered
    rings, out, _ = scan_with([{"number": 5, "state": "MERGED", "merged": True, "body": body},
                               {"number": 6, "state": "OPEN", "merged": False, "body": body}])
    assert rings == [("ack", "agent-notebook")], rings
    # repair: an open work PR that sits as a green draft, or with red checks, for 10 minutes or more rings repair; a fresh one, a pending one
    # and a ready green one wait (the sweep merges it)
    def open_pr(draft, state, minutes_old):
        return {"number": 6, "state": "OPEN", "merged": False, "isDraft": draft, "body": body,
                "commits": {"nodes": [{"commit": {"committedDate": ago(minutes=minutes_old), "statusCheckRollup": {"state": state}}}]}}
    ring_repair = [("ring", "agent-notebook", "TASK-0011", "--step", "repair"), ("ack", "agent-notebook", "--keep", "TASK-0011")]
    rings, out, _ = scan_with([open_pr(True, "SUCCESS", 30)])
    assert rings == ring_repair, rings
    rings, out, _ = scan_with([open_pr(False, "FAILURE", 30)])
    assert rings == ring_repair, rings
    for wait in (open_pr(True, "SUCCESS", 3), open_pr(True, "PENDING", 30), open_pr(False, "SUCCESS", 30), open_pr(False, "PENDING", 30)):
        rings, out, _ = scan_with([wait])
        assert rings == [("ack", "agent-notebook")], (wait, rings)
    # a refused check-state read (no Checks permission): the step stays wait, one finding says so, and work and close are not affected
    rings, out, _ = scan_with([open_pr(True, "SUCCESS", 30)], repair_fail=True)
    assert rings == [("ack", "agent-notebook")] and "scan error: check state of the work pull request of TASK-0011" in out, (rings, out)
    rings, out, _ = scan_with([{"number": 5, "state": "MERGED", "merged": True, "body": body}], repair_fail=True)
    assert rings == [("ring", "agent-notebook", "TASK-0011", "--step", "close"), ("ack", "agent-notebook", "--keep", "TASK-0011")], rings
    # the line must be exact: a longer label, or the line quoted inside other text, is not this task's work
    rings, out, _ = scan_with([{"number": 7, "state": "MERGED", "merged": True, "body": "Notebook-Work: TASK-00111\nsee Notebook-Work: TASK-0011 later"}])
    assert rings == [("ring", "agent-notebook", "TASK-0011", "--step", "work"), ("ack", "agent-notebook", "--keep", "TASK-0011")], rings
    # an open notebook pull request on the task note (the claim, a close or a reset) is waiting: no search, no ring
    rings, out, _ = scan_with([], extra_prs=[(9, ["01-notes/01t-tasks/%016d.md" % 2])])
    assert rings == [("ack", "agent-notebook")] and ("search", "TASK-0011") not in FakeGH.calls, (rings, FakeGH.calls)
    # a failed search: a finding, and neither a ring nor an ack, so the open ring keeps its gap
    posts = setup("stepfail")
    rings = []
    m.hub = lambda args: rings.append(tuple(args))
    FakeGH.search_fail = True
    FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=1)])))
    rc, out = run("run")
    assert rings == [] and "scan error: work pull requests of TASK-0011" in out, (rings, out)
    # a stale claim is not stepped and not acked: its own stale wake handles it
    posts = setup("stepstale")
    rings = []
    m.hub = lambda args: rings.append(tuple(args))
    FakeGH.answer = data(board(note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=4)])))
    run("run")
    assert rings == [] and ("search", "TASK-0011") not in FakeGH.calls, (rings, FakeGH.calls)
    # a ready task rings claim; dry-run passes --dry-run and never acks
    posts = setup("stepclaim")
    rings = []
    m.hub = lambda args: rings.append(tuple(args))
    FakeGH.answer = data(board(note("TASK-0010")))
    run("dry-run")
    assert rings == [("ring", "agent-notebook", "TASK-0010", "--step", "claim", "--dry-run")], rings


def c16():
    # the real graphql() names the first error GitHub gives, so a finding says why
    real = fresh("gq")
    g = real.GitHub.__new__(real.GitHub)
    g.token = "t"
    real.http = lambda *a, **k: (200, {"errors": [{"type": "FORBIDDEN", "message": "Resource not accessible\nby integration"}]})
    try:
        g.graphql("q", {})
        assert False, "no error raised"
    except real.ScanError as e:
        assert str(e) == "GitHub's GraphQL API returned 200 with errors: FORBIDDEN Resource not accessible by integration", str(e)
    real.http = lambda *a, **k: (502, {})
    try:
        g.graphql("q", {})
        assert False, "no error raised"
    except real.ScanError as e:
        assert str(e) == "GitHub's GraphQL API returned 502", str(e)


def c17():
    # the watch call's own token also asks for Checks and Commit statuses (read), and drops statuses when refused
    mm = fresh("wtok")
    seen = []
    refuse = [False]

    def http(method, url, bearer, body=None):
        seen.append((method, url, bearer, body))
        if url.endswith("/installation") and method == "GET":
            return 200, {"id": 42}
        if url.endswith("/access_tokens"):
            if refuse[0] and "statuses" in body["permissions"]:
                return 422, {"message": "permissions not accepted"}
            return 201, {"token": "ghs_X"}
        return 204, None
    mm.http = http
    json.dump({"github_app_id": 1}, open(os.path.join(mm.WORK, "ci-runner.json"), "w"))
    base = {"contents": "read", "pull_requests": "read"}
    mm.GitHub(checks=True).close()
    asks = [s[3]["permissions"] for s in seen if s[1].endswith("/access_tokens")]
    assert asks == [dict(base, checks="read", statuses="read")], asks
    seen.clear()
    refuse[0] = True
    mm.GitHub(checks=True).close()
    asks = [s[3]["permissions"] for s in seen if s[1].endswith("/access_tokens")]
    assert asks == [dict(base, checks="read", statuses="read"), dict(base, checks="read")], asks
    seen.clear()
    mm.GitHub().close()
    asks = [s[3]["permissions"] for s in seen if s[1].endswith("/access_tokens")]
    assert asks == [base], asks
    # a watch run opens and closes its own session, after the board's
    posts = setup("wopen")
    json.dump({"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 7}}, "watch": True}, open(os.path.join(m.WORK, "pickup.json"), "w"))
    FakeGH.answer = data(board(note("TASK-0010")))
    FakeGH.watch = wprs()
    run("dry-run")
    assert "open+checks" in FakeGH.calls and FakeGH.calls.count("close") == 2, FakeGH.calls


# ---- 19 ntfy after two failed findings posts
def c19():
    posts = setup("ntfy")
    sent = []
    m.ntfy_findings = lambda n: sent.append(n) or 0
    B = [note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=5)])]
    FakeGH.answer = data(board(*B))
    m.post_findings = lambda n: posts.append(("findings", n)) or 1
    rc, out = run("run")
    assert sent == [] and "checkpoint-note failed (rc 1)" in out, (sent, out)       # one failed post: no ntfy line
    rc, out = run("run")
    assert sent == [1] and "sent the finding count through ntfy after 2 failed posts" in out, (sent, out)
    rc, out = run("run")
    assert sent == [1] and "ntfy" not in out, (sent, out)                           # a third failing run sends none
    rep = json.load(open(os.path.join(m.WORK, "state", "pickup-scan.json")))
    assert rep["post_fails"] == 3 and rep["ntfy_sent"] is True, rep
    m.post_findings = lambda n: posts.append(("findings", n)) or 0                  # a success resets the count
    run("run")
    rep = json.load(open(os.path.join(m.WORK, "state", "pickup-scan.json")))
    assert rep["post_fails"] == 0 and rep["ntfy_sent"] is False, rep
    # dry-run never counts or sends
    posts = setup("ntfy-dry")
    m.ntfy_findings = lambda n: sent.append(("dry", n)) or 0
    FakeGH.answer = data(board(*B))
    m.post_findings = lambda n: posts.append(("findings", n)) or 1
    run("dry-run"); run("dry-run"); run("dry-run")
    assert [x for x in sent if isinstance(x, tuple)] == [], sent
    # a failing ntfy-note (no token) prints one line, sends nothing, and is tried again; the scan does not crash
    posts = setup("ntfy-fail")
    tries = []
    m.ntfy_findings = lambda n: tries.append(n) or 1
    FakeGH.answer = data(board(*B))
    m.post_findings = lambda n: 1
    run("run")
    rc, out = run("run")
    rc, out2 = run("run")
    assert tries == [1, 1] and "ntfy-note failed (rc 1); the next run tries again" in out and "ntfy-note failed (rc 1)" in out2, (tries, out, out2)
    # the real wrapper's absence is a returned code, not a crash
    mm = fresh("ntfy-missing")
    mm.LIBEXEC = os.path.join(tmp, "no-such-folder")
    assert mm.ntfy_findings(2) == 127


def c21():
    # the close gate: a done-check on the task note is re-run (stubbed here) before close is rung
    body = "Notebook-Work: TASK-0011\n"
    merged = [{"number": 5, "state": "MERGED", "merged": True, "body": body}]
    ran = []
    def scan_once(name_oid, extra, mode="run", code=0, line="ok"):
        rings = []
        m.hub = lambda args: rings.append(tuple(args))
        m.fetch_main = lambda token, oid: (ran.append(("fetch", token, oid)), b"archive")[1]
        m.run_gate = lambda cmd, archive: (ran.append(("gate", cmd)), (code, line))[1]
        FakeGH.prs = {"TASK-0011": merged}
        FakeGH.answer = data(board(note("TASK-0010"), note("TASK-0011", state="doing", extra=["doing-since: " + ago(hours=1)] + extra)), oid=name_oid)
        rc, out = run(mode)
        return [r[4] for r in rings if r[:2] == ("ring", "agent-notebook") and r[2] == "TASK-0011"], out
    h1, h2, h3 = "a" * 40, "b" * 40, "c" * 40
    check_line = ['done-check: "test -f x"']
    # no done-check: closes as before and runs nothing
    setup("gate0"); ran.clear()
    steps, out = scan_once(h1, [])
    assert steps == ["close"] and ran == [], (steps, ran)
    # a passing check closes
    setup("gate1"); ran.clear()
    steps, out = scan_once(h1, check_line)
    assert steps == ["close"] and ran == [("fetch", "fake-token", h1), ("gate", "test -f x")], (steps, ran)
    # a failing check rings work, with the finding; the same head is not run or counted twice
    setup("gate2"); ran.clear()
    steps, out = scan_once(h1, check_line, code=1, line="no such file")
    assert steps == ["work"] and "gate: TASK-0011 attempt 1 of 3 failed: no such file" in out, (steps, out)
    n = len(ran)
    steps, out = scan_once(h1, check_line, code=1)
    assert steps == ["work"] and len(ran) == n and "attempt 1 of 3" in out, (steps, ran, out)
    # a new head counts again; the third failure rings nothing and says so; a retry is never past 3
    steps, out = scan_once(h2, check_line, code=1, line="still missing")
    assert steps == ["work"] and "attempt 2 of 3 failed: still missing" in out, (steps, out)
    steps, out = scan_once(h3, check_line, code=124, line="timed out")
    assert steps == [] and "gate: TASK-0011 failed 3 of 3 tries: timed out" in out, (steps, out)
    # a pass after failures clears the count
    setup("gate3"); ran.clear()
    scan_once(h1, check_line, code=1)
    steps, out = scan_once(h2, check_line, code=0)
    assert steps == ["close"] and "attempt" not in out, (steps, out)
    # dry-run never runs the command
    setup("gate4"); ran.clear()
    steps, out = scan_once(h1, check_line, mode="dry-run", code=1)
    assert steps == ["close"] and ran == [], (steps, ran)
    # the gate itself failing (99) or the archive failing closes as before, with a finding
    setup("gate5"); ran.clear()
    steps, out = scan_once(h1, check_line, code=99)
    assert steps == ["close"] and "gate: TASK-0011 could not run (the gate failed); closing as before" in out, (steps, out)
    # done_check reads one line, strips quotes, refuses a multi-line or empty value
    assert m.done_check({"done-check": "'make test'"}) == "make test" and m.done_check({}) == "" and m.done_check({"done-check": "x" * 501}) == ""
def c22():
    # a claim or close PR on the task's note that sits as a green draft or red is rung for repair; a fresh, pending or ready-green one waits
    def pr(draft, state, minutes_old, n=40):
        return {"number": n, "state": "OPEN", "isDraft": draft,
                "commits": {"nodes": [{"commit": {"committedDate": ago(minutes=minutes_old), "statusCheckRollup": {"state": state}}}]}}
    def go(task_state, prnode, files_of=None, repair_fail=False):
        posts = setup("rn%d" % len(FakeGH.calls))
        FakeGH.repair_fail = repair_fail
        rings = []
        m.hub = lambda args: rings.append(tuple(args))
        extra = ["doing-since: " + ago(hours=1)] if task_state == "doing" else []
        FakeGH.prs = {}
        FakeGH.by_number = {40: prnode}
        FakeGH.answer = data(board(note("TASK-0011", state=task_state, extra=extra)), prs=[(40, [TASKS + "/" + files_of or "x"])])
        rc, out = run("run")
        return rings, out
    # which file the note has: the fixture names it from the label; take it from the board helper
    nm = board(note("TASK-0011"))[0][0]
    rep = [("ring", "agent-notebook", "TASK-0011", "--step", "repair"), ("ack", "agent-notebook", "--keep", "TASK-0011")]
    for state in ("doing", "ready"):
        rings, out = go(state, pr(True, "SUCCESS", 30), nm)
        assert rings == rep, (state, rings, out)
        rings, out = go(state, pr(False, "FAILURE", 30), nm)
        assert rings == rep, (state, rings)
        for wait in (pr(True, "SUCCESS", 3), pr(True, "PENDING", 30), pr(False, "SUCCESS", 30)):
            rings, out = go(state, wait, nm)
            assert rings == [("ack", "agent-notebook")], (state, wait, rings)
    # a refused check read: wait, one finding
    rings, out = go("doing", pr(True, "SUCCESS", 30), nm, repair_fail=True)
    assert rings == [("ack", "agent-notebook")] and "scan error: check state of the pull request on the note of TASK-0011" in out, (rings, out)


CASES = {"1": ("token for the notebook alone, Contents and Pull requests read only, signed JWT, revoked", c1),
         "2": ("parity with task_board.py next and stale on 300 random task sets (skip list included)", c2),
         "3": ("announces the first ready task; cap 1; a claim over 3 hours, or with no doing-since, is a finding", c3),
         "3b": ("two notes with one label sort and do not crash the scan", c3b),
         "4": ("a task an open pull request changes is left out and counts as in flight; a cut-off list is a finding", c4),
         "5": ("dry-run prints what it would post, posts nothing and keeps no memory", c5),
         "6": ("posts a new label once; a returning label posts again; failed posts retry; findings post as a count", c6),
         "12": ("an unclaimed announcement is posted again after 30 minutes, 3 posts at most, then an unclaimed finding; a claim resets it; dry-run keeps no memory", c12),
         "13": ("a stale claim also posts the stale wake once per key (its own key), dry-run keeps no memory, a failed wake retries", c13),
         "7": ("a scan that can't run, a crash and a project with no pull request number are findings", c7),
         "8": ("show prints the last report; a second run at once does nothing", c8),
         "14": ("watch (off by default): a green clean PR or a red one over 10 minutes, and a claim over 30 minutes with no PR on its task note, are findings; a watch failure does not stop the board", c14),
         "15": ("a doing task is rung for work, then close once a pull request with the exact Notebook-Work line merged; an open one or an open PR on its note waits; stale is not stepped; a failed search neither rings nor acks", c15),
         "16": ("a GraphQL error finding names GitHub's first error type and message, cut to one line", c16),
         "17": ("the watch call's own token also asks Checks and Commit statuses (read), drops statuses if refused, and is closed", c17),
         "18": ("the cap: a project may have up to its pickup.json cap in flight, 1 by default; a ring is per task and the ack keeps the tasks rung", c18),
         "19": ("two failed findings posts in a row send one ntfy line, a third none, a success resets the count; dry-run counts nothing; a failing ntfy-note retries", c19),
         "21": ("the close gate: a task with a done-check is re-run before close; a pass closes, a failure rings work (once per main head, 3 at most, then nothing); no check closes as before; dry-run runs nothing; a gate fault closes with a finding", c21),
         "22": ("a claim or close PR on the task note that sits as a green draft or red for 10 minutes is rung for repair; fresh, pending and ready-green wait; a refused check read is a finding", c22),
         "11": ("read-only and no model: one DELETE (its own token), two POSTs (token, GraphQL), no model named", c11)}
for n, (text, fn) in CASES.items():
    check(n, text, fn)
print("\n".join(results))
sys.exit(1 if any(r.startswith("FAIL") for r in results) else 0)
PY

python3 -I "$t/harness.py" "$files/pickup-scan.py" "$t" "$oracle" all > "$t/h.out" 2> "$t/h.err"
rc=$?
cat "$t/h.out"
grep -E '^ +parity:' "$t/h.err" | sed 's/^ */      /'
if [[ $rc != 0 ]]; then fail=1; sed -n '1,20p' "$t/h.err"; fi

# 21b. the gate script (pickup-gate.sh) takes no argument and reads the command (base64, line 1) and main's archive from
# stdin; it makes its own folder and drops to pickup-gate before it unpacks or runs anything
gate=$files/pickup-gate.sh
if bash -n "$gate" && grep -q 'unshare --net setpriv' "$gate" && grep -q -- '--no-new-privs' "$gate" && grep -q -- '--clear-groups' "$gate" \
   && grep -q 'pickup-gate.sh ""' "$role/templates/sudoers.j2"; then
  bash "$gate" /tmp </dev/null >/dev/null 2>&1; r1=$?
  printf '%s\n' "$(printf '' | base64)" | bash "$gate" >/dev/null 2>&1; r2=$?
  if [[ $r1 == 99 && $r2 == 99 ]]; then ok "21b. pickup-gate.sh refuses any argument and an empty command (exit 99); the sudoers line takes no argument; it drops privileges and the network before it unpacks or runs"; else bad "21b. pickup-gate.sh refusals gave $r1 and $r2"; fi
else
  bad "21b. pickup-gate.sh or its sudoers line is missing the isolation"
fi
# 21c. as root, for real: the user is made if it is missing, a check runs as pickup-gate on an archive piped in, cannot read a
# root-only file (also through a symlink inside the archive), has no network, cannot write outside its folder, and is time-limited
made=0
if [[ $(id -u) == 0 ]] && command -v useradd >/dev/null && unshare --net true 2>/dev/null; then
  id -u pickup-gate >/dev/null 2>&1 || { useradd -r -s /usr/sbin/nologin pickup-gate && made=1; }
  mkdir -p "$t/keys" "$t/arc/main-abc"; echo s > "$t/keys/k"; chmod 0700 "$t/keys"; chmod 0400 "$t/keys/k"
  echo hi > "$t/arc/main-abc/x"; ln -s "$t/keys/k" "$t/arc/main-abc/link"
  tar -czf "$t/arc.tgz" -C "$t/arc" main-abc
  chk="test -f x; id -un; cat $t/keys/k 2>&1; cat link 2>&1; curl -s -m 3 -o /dev/null https://example.com; echo curl=\$?; touch /usr/zz 2>&1"
  o=$( { printf '%s\n' "$(printf '%s' "$chk" | base64 -w0)"; cat "$t/arc.tgz"; } | bash "$gate" 2>&1 )
  { printf '%s\n' "$(printf '%s' 'sleep 30' | base64 -w0)"; cat "$t/arc.tgz"; } | PICKUP_GATE_SECONDS=2 bash "$gate" >/dev/null 2>&1; r3=$?
  if grep -q '^pickup-gate$' <<<"$o" && grep -q 'Permission denied' <<<"$o" && ! grep -q '^s$' <<<"$o" && ! grep -q 'curl=0' <<<"$o" && [[ $r3 == 124 ]]; then
    ok "21c. a check runs as pickup-gate on an archive from stdin, cannot read a root-only file (also through a symlink in the archive), has no network, cannot write outside its folder, and stops at the time limit (124)"
  else bad "21c. $o / rc $r3"; fi
  [[ $made == 1 ]] && userdel pickup-gate 2>/dev/null
else
  echo "skip 21c (needs root, useradd and network namespaces): not tested here"
fi

# 9
w1=$(bash "$files/pickup-scan.sh" sweep 2>&1; echo "rc=$?")
w2=$(bash "$files/pickup-scan.sh" run extra 2>&1; echo "rc=$?")
w3=$(bash "$files/pickup-scan.sh" 2>&1; echo "rc=$?")
nsudo=$(python3 - "$role" <<'PY'
import sys, yaml, jinja2
role = sys.argv[1] + "/"
d = yaml.safe_load(open(role + "defaults/main.yml"))
ws = {w["name"]: w for w in d["agent_box_wrappers"]}
env = jinja2.Environment(loader=jinja2.FileSystemLoader(role + "templates"))
env.filters["regex_replace"] = lambda s, a, b: __import__("re").sub(a, b, s)
env.filters["bool"] = bool
txt = env.get_template("sudoers.j2").render(agent_box_wrappers=[ws["pickup-scan"], ws["pickup-note"]], agent_box_user="sess",
        agent_box_keys_user="keys", agent_box_libexec_dir="/x", agent_box_self_apply=False, agent_box_runner_user="run")
sess = [l for l in txt.splitlines() if l.startswith("sess ALL=")]
run = [l for l in txt.splitlines() if l.startswith("run ALL=")]
print(ws["pickup-scan"]["args"] == ["dry-run", "run", "show"], ws["pickup-note"]["args"] == ["post *", "log"], sess == [
    "sess ALL=(keys) NOPASSWD: /x/pickup-scan.sh dry-run, /x/pickup-scan.sh show",
    "sess ALL=(keys) NOPASSWD: /x/pickup-note.sh log"], run == [],
    d["agent_box_pickup_mode"] == "run", d["agent_box_pickup_scan"] is False, d["agent_box_pickup_projects"] == {"agent-notebook": {"repo": "agent-notebook", "number": 753, "cap": 3}, "hub": {"repo": "agent-notebook", "number": 1057},
    "central-hub": {"repo": "agent-notebook", "number": 1077}},
    d["agent_box_pickup_scan_on_calendar"] == "*-*-* *:00/2:00 UTC")
PY
)
tasks=$(cat "$role/tasks/main.yml")
svc=$(cat "$role/templates/pickup-scan.service.j2")
tmr=$(cat "$role/templates/pickup-scan.timer.j2")
specs=$(cat "$role/meta/argument_specs.yml")
cal=$(systemd-analyze calendar --iterations=3 "*-*-* *:00/2:00 UTC" 2>/dev/null | grep -c 'Next elapse\|Iter\.' || true)
if [[ $w1 == *"usage: pickup-scan dry-run | run | show"*"rc=2" && $w2 == *"rc=2" && $w3 == *"rc=2" &&
      $nsudo == "True True True True True True True True" &&
      $tasks == *'dest: "{{ agent_box_libexec_dir }}/pickup-scan.py"'* && $tasks == *"name: pickup-scan.timer"* &&
      $tasks == *'dest: "{{ agent_box_work_dir }}/pickup.json"'* &&
      $svc == *"ExecStart={{ agent_box_libexec_dir }}/pickup-scan.sh {{ agent_box_pickup_mode }}"* && $svc == *"SuccessExitStatus=3"* &&
      $svc == *"User={{ agent_box_keys_user }}"* && $tmr == *"OnCalendar={{ agent_box_pickup_scan_on_calendar }}"* &&
      $specs == *"choices: [dry-run, run]"* ]]; then
  ok "9. the wrapper passes dry-run, run and show only; sessions get dry-run, show and pickup-note log, the runner nothing; the role installs the scripts, settings, service (exit 3 ok, run for agent-notebook on #753 and hub on #1057, central-hub on #1077) and a 2-minute timer"
else bad "9. [$w1] [$w2] [$w3] [$nsudo]"; fi
if command -v systemd-analyze >/dev/null 2>&1; then
  if systemd-analyze calendar "*-*-* *:00/2:00 UTC" >/dev/null 2>&1 && [[ ${cal:-0} -ge 1 ]]; then
    ok "9b. the timer's calendar parses with systemd-analyze"
  else bad "9b. systemd-analyze did not accept the timer's calendar"; fi
fi

# 10
if (cd "$oracle" && grep -q "$(sha256sum task_board.py | cut -d' ' -f1)" README.md && grep -q "$(sha256sum task_owners.py | cut -d' ' -f1)" README.md); then
  ok "10. the oracle's copies still have the hashes its README records"
else bad "10. pickup-oracle/ differs from the hashes in its README"; fi

# 20 the ntfy-note wrapper, against a fake curl and a throwaway keys folder
mkdir -p "$t/nwork/state" "$t/nkeys/ntfy" "$t/nbin"
sed "s|^keys=/etc/agent-keys|keys=$t/nkeys|; s|^work=/var/lib/agent-box|work=$t/nwork|; s|^export HOME=\$work PATH=.*|export HOME=\$work PATH=$t/nbin:/usr/local/bin:/usr/bin:/bin|" \
  "$files/ntfy-note.sh" > "$t/ntfy-note.sh"
cat > "$t/nbin/curl" <<'F'
#!/bin/bash
cat >> "$FAKE_STDIN"
printf '%s\n' "$*" >> "$FAKE_ARGV"
printf '200'
F
chmod +x "$t/nbin/curl"
export FAKE_STDIN=$t/n.stdin FAKE_ARGV=$t/n.argv
n1=$(bash "$t/ntfy-note.sh" post 2 2>&1; echo "rc=$?")
echo '{"url": "https://ntfy.example.test/box"}' > "$t/nwork/ntfy-note.json"
n2=$(bash "$t/ntfy-note.sh" post 2 2>&1; echo "rc=$?")
printf 'tk_SECRETVALUE\n' > "$t/nkeys/ntfy/agent-box.token"
n3=$(bash "$t/ntfy-note.sh" post 2 2>&1; echo "rc=$?")
n4=$(bash "$t/ntfy-note.sh" post 0 2>&1; echo "rc=$?")
n5=$(bash "$t/ntfy-note.sh" post 2 extra 2>&1; echo "rc=$?")
if [[ $n1 == *"ntfy-note.json is missing"*"rc=1" && $n2 == *"no publish token"*"rc=1" &&
      $n3 == *"sent one line through ntfy"*"rc=0" && $n4 == *"rc=2" && $n5 == *"rc=2" &&
      $(cat "$t/n.stdin") == *"Bearer tk_SECRETVALUE"* && $(cat "$t/n.argv") != *SECRETVALUE* &&
      $(cat "$t/n.argv") == *"https://ntfy.example.test/box"* && $(cat "$t/n.argv") == *"2 finding(s) on the agent box"* &&
      $n3 != *SECRETVALUE* && $(cat "$t/nwork/state/ntfy-note.log") != *SECRETVALUE* && $(cat "$t/nwork/state/ntfy-note.log") != *ntfy.example* ]]; then
  ok "20. ntfy-note: no address or token is a printed line and exit 1; post N publishes one line with the token on stdin only; a bad count is a usage error; the token and address are never printed or logged"
else bad "20. ntfy-note [$n1] [$n2] [$n3] [$n4] [$n5]"; fi
if [[ $(cat "$role/tasks/main.yml") == *'dest: "{{ agent_box_work_dir }}/ntfy-note.json"'* &&
      $(cat "$role/defaults/main.yml") == *"- name: ntfy-note"*'args: ["post *", log]'*"session_args: []"* ]]; then
  ok "20b. the role writes the ntfy-note address file and gives sessions no sudo line for the wrapper"
else bad "20b. role wiring for ntfy-note"; fi

exit $fail
