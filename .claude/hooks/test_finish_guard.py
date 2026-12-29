#!/usr/bin/env python3
"""Tests for finish_guard.py, run against throwaway repositories and a stand-in for `gh`."""
import json, os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "finish_guard.py")
FAILURES = []
URL = "https://github.com/o/r/pull/"

def check(name, cond, detail=""):
    print(("  ok   " if cond else "  FAIL ") + name + ("" if cond else "  " + str(detail)))
    if not cond: FAILURES.append(name)

# Answers `gh pr view <url|number|nothing>` from a file, and logs every call.
GH = '''#!/usr/bin/env python3
import json, os, sys
here = os.path.dirname(os.path.abspath(__file__))
open(os.path.join(here, "calls"), "a").write(" ".join(sys.argv[1:]) + "\\n")
pulls = json.load(open(os.path.join(here, "pulls.json")))
key = sys.argv[3].rsplit("/", 1)[-1] if not sys.argv[3].startswith("-") else "current"
if key not in pulls: sys.exit(1)
print(json.dumps(pulls[key]))
'''

class Repo:
    """A clone with a branch `fix/x`, squash-merged on the remote as PR 7."""
    def __init__(self, base):
        self.base, self.root, self.bin = base, os.path.join(base, "main"), os.path.join(base, "bin")
        os.makedirs(self.root); os.makedirs(self.bin)
        with open(os.path.join(self.bin, "gh"), "w") as f: f.write(GH)
        os.chmod(os.path.join(self.bin, "gh"), 0o755)
        self.git("init", "-q", "-b", "main"); self.git("config", "user.email", "t@t"); self.git("config", "user.name", "t")
        self.git("remote", "add", "origin", "git@github.com:o/r.git")
        self.commit("base", "a"); self.git("checkout", "-q", "-b", "fix/x"); self.commit("one", "b")
        self.head = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "--detach", "main"); self.commit("squashed", "b")
        self.merge = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "main")
        self.set("OPEN")
    def git(self, *a, cwd=None):
        return subprocess.run(["git", *a], cwd=cwd or self.root, capture_output=True, text=True, check=True).stdout.strip()
    def commit(self, msg, name):
        with open(os.path.join(self.root, name), "w") as f: f.write(msg)
        self.git("add", name); self.git("commit", "-qm", msg)
    def set(self, state, **more):
        pull = {"number": 7, "url": URL+"7", "state": state, "baseRefName": "main", "headRefName": "fix/x", "headRefOid": self.head,
                "mergeCommit": {"oid": self.merge} if state == "MERGED" else None, "isCrossRepository": False, **more}
        with open(os.path.join(self.bin, "pulls.json"), "w") as f: json.dump({"7": pull, "current": pull}, f)
    def calls(self):
        try: return open(os.path.join(self.bin, "calls")).read().count("\n")
        except FileNotFoundError: return 0
    def hook(self, event, session="s", cwd=None, **more):
        payload = {"hook_event_name": event, "session_id": session, "cwd": cwd or self.root, **more}
        p = subprocess.run([sys.executable, GUARD], input=json.dumps(payload), capture_output=True, text=True,
                           env={**os.environ, "PATH": self.bin + os.pathsep + os.environ["PATH"]})
        return p.returncode, p.stdout, p.stderr
    def bash(self, cmd, out=""):
        return self.hook("PostToolUse", tool_name="Bash", tool_input={"command": cmd}, tool_response={"stdout": out})
    def create(self): return self.bash("gh pr create --fill", f"see {URL}3\n{URL}7\n")

def fresh(fn):
    with tempfile.TemporaryDirectory() as base: fn(Repo(os.path.realpath(base)))

def merged_elsewhere(r):
    print("merged by GitHub or the user, after the turn")
    r.create()
    rc, out, err = r.hook("UserPromptSubmit")
    check("an open PR says nothing", (rc, out, err) == (0, "", ""), (rc, out, err))
    rc, out, err = r.hook("Stop")
    check("and does not hold the turn", rc == 0 and not err, err)
    r.set("MERGED")
    rc, out, err = r.hook("UserPromptSubmit", session="other")
    check("another session is not told", out == "", out)
    rc, out, err = r.hook("UserPromptSubmit")
    told = json.loads(out)["hookSpecificOutput"] if out else {}
    check("the next message brings the news", rc == 0 and told.get("hookEventName") == "UserPromptSubmit"
          and URL+"7" in told.get("additionalContext", "") and "finish-pr" in told["additionalContext"], (out, err))
    rc, out, err = r.hook("UserPromptSubmit")
    check("once", out == "", out)
    rc, out, err = r.hook("Stop", stop_hook_active=True)
    check("a turn that is already held is let go", rc == 0, err)
    rc, out, err = r.hook("Stop")
    check("the end of the turn names what is left", rc == 2 and "local branch `fix/x`" in err
          and "does not have the merge commit" in err and "finish-pr" in err, err)
    rc, out, err = r.hook("Stop")
    check("once", rc == 0 and not err, err)
    before = r.calls(); r.hook("UserPromptSubmit"); r.hook("Stop")
    check("a finished PR costs no more calls to GitHub", r.calls() == before)
fresh(merged_elsewhere)

def merged_here(r):
    print("merged by a command")
    r.set("MERGED")
    r.bash("GH_TOKEN=x gh pr merge 7 --squash --match-head-commit abc")
    r.git("merge", "-q", "--ff-only", r.merge); r.git("branch", "-D", "fix/x")
    rc, out, err = r.hook("Stop")
    check("nothing is left, nothing is said", rc == 0 and not err, err)
fresh(merged_here)

def merge_forms(r):
    r.set("MERGED")
    for i, cmd in enumerate(("gh pr merge 7 --squash", "gh pr merge --squash -t 'a title' 7", "gh pr merge --squash",
                             f"gh pr merge {URL}7 2>&1 | tail -1", "cd . && gh pr merge -R o/r 7")):
        r.hook("PostToolUse", session=f"m{i}", tool_name="Bash", tool_input={"command": cmd}, tool_response={})
        rc, out, err = r.hook("Stop", session=f"m{i}")
        check(f"follows {cmd!r}", rc == 2 and "fix/x" in err, err)
    for cmd in ("gh pr view 7", "echo gh pr merge 7", "git merge x"):
        r.hook("PostToolUse", session="n", tool_name="Bash", tool_input={"command": cmd}, tool_response={"stdout": URL+"7"})
        rc, out, err = r.hook("Stop", session="n")
        check(f"ignores {cmd!r}", rc == 0 and not err, err)
fresh(merge_forms)

def keeps_work(r):
    print("what must not be offered for removal")
    tree = os.path.join(r.base, "tree"); r.git("worktree", "add", "-q", tree, "fix/x")
    r.create(); r.set("MERGED"); r.hook("UserPromptSubmit")
    with open(os.path.join(tree, "late"), "w") as f: f.write("late")
    r.git("add", "late", cwd=tree); r.git("commit", "-qm", "late", cwd=tree)
    rc, out, err = r.hook("Stop")
    check("a branch with a later commit is named as one to keep", rc == 2 and "KEEP the branch `fix/x`" in err
          and tree not in err, err)
fresh(keeps_work)

def worktree(r):
    tree = os.path.join(r.base, "tree"); r.git("worktree", "add", "-q", tree, "fix/x")
    r.create(); r.set("MERGED"); r.hook("UserPromptSubmit")
    rc, out, err = r.hook("Stop", cwd=tree)
    check("finds the worktree, from inside it too", rc == 2 and tree in err and "leave it first" in err, err)
fresh(worktree)

def fork(r):
    r.create(); r.set("MERGED", isCrossRepository=True); r.hook("UserPromptSubmit")
    rc, out, err = r.hook("Stop")
    check("a fork's branch is not confused with ours", "local branch" not in err, err)
fresh(fork)

def elsewhere(r):
    r.set("MERGED", url="https://github.com/o/other/pull/7")
    r.bash("gh pr merge 7 -R o/other"); r.bash("gh pr create -R o/other", "https://github.com/o/other/pull/7")
    rc, out, err = r.hook("UserPromptSubmit"); rc2, _, err2 = r.hook("Stop")
    check("a PR of another repository is left alone", not out and rc2 == 0 and not err2, (out, err2))
fresh(elsewhere)

def stacked(r):
    r.create(); r.set("MERGED", baseRefName="feature/base"); r.hook("UserPromptSubmit")
    rc, out, err = r.hook("Stop")
    check("a PR into another branch says nothing about main", "local `main`" not in err and "fix/x" in err, err)
fresh(stacked)

def old(r):
    folder = os.path.join(r.root, ".git", "claude-agent-guard", "pulls")
    r.create(); r.hook("PostToolUse", session="old", tool_name="Bash", tool_input={"command": "gh pr create"},
                       tool_response={"stdout": URL+"5"})
    for name in os.listdir(os.path.join(folder, "old")): os.utime(os.path.join(folder, "old", name), (1, 1))
    r.create()
    check("records of long-gone sessions are removed", sorted(os.listdir(folder)) == ["s"], os.listdir(folder))
fresh(old)

def closed(r):
    r.create(); r.set("CLOSED")
    rc, out, err = r.hook("UserPromptSubmit"); rc2, _, err2 = r.hook("Stop")
    check("a closed PR is not a merged one", out == "" and rc2 == 0 and not err2, (out, err2))
fresh(closed)

def trouble(r):
    print("robustness")
    r.create()
    with open(os.path.join(r.bin, "pulls.json"), "w") as f: f.write("{}")
    rc, out, err = r.hook("UserPromptSubmit")
    check("GitHub not answering stops nothing", rc == 0 and out == "", (rc, out, err))
    r.set("MERGED")
    rc, out, err = r.hook("UserPromptSubmit")
    check("and it is asked again next time", URL+"7" in out, out)
    rc, out, err = r.hook("UserPromptSubmit", cwd=r.base)
    check("a directory that is not a repository is ignored", rc == 0 and not out, (out, err))
    p = subprocess.run([sys.executable, GUARD], input="not json", capture_output=True, text=True)
    check("a malformed payload never blocks", p.returncode == 0)
fresh(trouble)

print("the real configuration")
with open(os.path.join(HERE, "..", "settings.json")) as f: hooks = json.load(f)["hooks"]
for event in ("PostToolUse", "UserPromptSubmit", "Stop"):
    check(f"wired for {event}", any("hooks/finish_guard.py" in x["command"] for h in hooks.get(event, []) for x in h["hooks"]))

print()
if FAILURES:
    print(f"{len(FAILURES)} FAILED: {FAILURES}"); sys.exit(1)
print("all tests passed")
