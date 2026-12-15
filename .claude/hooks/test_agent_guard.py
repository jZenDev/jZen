#!/usr/bin/env python3
"""Tests for agent_guard.py, run against a throwaway repository and the real agent-map.json."""
import json, os, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "agent_guard.py")
FAILURES = []

def check(name, cond, detail=""):
    print(("  ok   " if cond else "  FAIL ") + name + ("" if cond else "  " + str(detail)))
    if not cond: FAILURES.append(name)

def use(name, ident, **inp):
    return {"type":"assistant","message":{"content":[{"type":"tool_use","name":name,"id":ident,"input":inp}]}}
def result(ident, text, error=False):
    return {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":ident,"is_error":error,
            "content":[{"type":"text","text":text}]}]}}
def note(ident, status="completed"):
    return {"type":"queue-operation","operation":"enqueue",
            "content":f"<task-notification>\n<tool-use-id>{ident}</tool-use-id>\n<status>{status}</status>"}
def background(agent, ident, brief="review", done=True):
    events = [use("Agent", ident, subagent_type=agent, description="d", prompt=brief),
              result(ident, "Async agent launched successfully.")]
    return events + ([note(ident)] if done else [])
def both(prefix="a", brief="review"):
    return background("jzen-reviewer", prefix+"1", brief) + background("docs-pass", prefix+"2", brief)
def opened_pr(ident="p1"):
    return [use("Bash", ident, command="gh pr create --fill"), result(ident, "https://github.com/o/r/pull/9")]

def run(root, cmd, events, cwd=None, tool="Bash"):
    tp = os.path.join(root, ".git", "t.jsonl")
    with open(tp,"w") as f:
        for e in events: f.write(json.dumps(e)+"\n")
    payload = {"hook_event_name":"PreToolUse","tool_name":tool,"cwd":cwd or root,
               "session_id":"s","transcript_path":tp,"tool_input":{"command":cmd}}
    p = subprocess.run([sys.executable,GUARD],input=json.dumps(payload),capture_output=True,text=True)
    return p.returncode, p.stderr

with tempfile.TemporaryDirectory() as root:
    def g(*a): return subprocess.run(["git",*a],cwd=root,capture_output=True,text=True,check=True)
    def write(path, text):
        full = os.path.join(root, path); os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full,"w") as f: f.write(text)
    def branch(name, *files):
        g("checkout","-q","-b",name,"origin/main")
        for f in files: write(f, name)
        g("add","-A"); g("commit","-qm",name)
    g("init","-q","-b","main"); g("config","user.email","t@t"); g("config","user.name","t")
    os.makedirs(os.path.join(root,".claude","hooks"))
    shutil.copy(os.path.join(HERE,"agent-map.json"), os.path.join(root,".claude","hooks"))
    write("README.md","x"); g("add","-A"); g("commit","-qm","init")
    g("update-ref","refs/remotes/origin/main","HEAD")
    branch("docs/only","docs/a.md","client/x/README.md")
    branch("feature/admin","admin/src/Page.tsx")
    branch("fix/code","server/zen-core/src/main/java/A.java")
    CREATE = "gh pr create --fill"

    print("a code change")
    rc,err = run(root, CREATE, [])
    check("blocks and names both agents", rc==2 and "jzen-reviewer" in err and "docs-pass" in err, err[:200])
    check("puts the reviewer before the docs pass", err.find("`jzen-reviewer`") < err.find("`docs-pass`"))
    check("tells Claude not to ask the user", "Do not ask the user" in err)
    check("gives the branch to put in the brief", "`fix/code`" in err)
    check("does not mention the browser check", "visual-verify" not in err)
    rc,err = run(root, CREATE, both())
    check("passes after both finished", rc==0, err[:200])
    rc,err = run(root, CREATE, background("jzen-reviewer","a1"))
    check("one is not enough", rc==2 and "`docs-pass`" in err and "`jzen-reviewer`" not in err, err[:200])

    print("what counts as a run")
    rc,err = run(root, CREATE, background("jzen-reviewer","a1",done=False)+background("docs-pass","a2"))
    check("launched but not finished does not count", rc==2 and "jzen-reviewer" in err)
    rc,err = run(root, CREATE, [use("Agent","a1",subagent_type="jzen-reviewer",prompt="x"),
                                result("a1","Agent type 'jzen-reviewer' not found",True)]+background("docs-pass","a2"))
    check("a failed launch does not count", rc==2 and "jzen-reviewer" in err)
    rc,err = run(root, CREATE, [use("Agent","a1",subagent_type="jzen-reviewer",prompt="x"),
                                result("a1","approve")]+background("docs-pass","a2"))
    check("a foreground run counts", rc==0, err[:200])
    rc,err = run(root, CREATE, background("jzen-reviewer","a1",done=False)+[note("a1","failed")]+background("docs-pass","a2"))
    check("a run that ended in failure does not count", rc==2)

    print("several PRs in one session")
    rc,err = run(root, CREATE, both()+opened_pr())
    check("runs spent on the previous PR do not count", rc==2, err[:200])
    rc,err = run(root, CREATE, both(brief="Review fix/code")+opened_pr())
    check("unless their brief names this branch", rc==0, err[:200])
    rc,err = run(root, CREATE, opened_pr()+both())
    check("runs after the previous PR count", rc==0, err[:200])
    rc,err = run(root, CREATE, both()+[use("Bash","p1",command=CREATE), result("p1","Blocked by the agent guard",True)])
    check("a blocked attempt is not a PR", rc==0, err[:200])

    print("which files call for it")
    g("checkout","-q","docs/only")
    rc,err = run(root, CREATE, [])
    check("a docs-only branch passes", rc==0, err[:200])
    rc,err = run(root, "gh pr create --head fix/code --fill", [])
    check("--head decides the branch", rc==2 and "`fix/code`" in err, err[:200])
    rc,err = run(root, "gh pr create --head=fix/code --fill", [])
    check("--head= too", rc==2)
    g("checkout","-q","feature/admin")
    rc,err = run(root, CREATE, [])
    check("an admin page also suggests the browser check", rc==2 and "visual-verify" in err, err[:300])
    rc,err = run(root, CREATE, both())
    check("which never blocks by itself", rc==0, err[:200])

    print("the escape hatch")
    rc,_ = run(root, 'SKIP_AGENTS="dependency bump only" gh pr create --fill', [])
    check("a stated reason passes", rc==0)
    for bad in ("SKIP_AGENTS=1", 'SKIP_AGENTS=""'):
        rc,_ = run(root, f"{bad} {CREATE}", [])
        check(f"{bad} is not a reason", rc==2)

    print("finding the command")
    rc,_ = run(root, 'export GH_TOKEN="$(gh auth token)"; git push -u origin x && gh pr create --title "a b"', [])
    check("inside a compound command", rc==2)
    for cmd in ("gh pr view 3", 'echo "gh pr create"', "cat > b.md <<'EOF'\ngh pr create\nEOF", "gh pr create --help"):
        rc,err = run(root, cmd, [])
        check(f"ignores {cmd.splitlines()[0]!r}", rc==0, err[:120])
    with tempfile.TemporaryDirectory() as elsewhere:
        rc,_ = run(root, f"cd {root} && {CREATE}", [], cwd=elsewhere)
        check("follows a cd to the repository", rc==2)
        rc,_ = run(root, CREATE, [], cwd=elsewhere)
        check("ignores a directory that is not a repository", rc==0)

    print("robustness")
    g("update-ref","-d","refs/remotes/origin/main")
    rc,err = run(root, CREATE, [])
    check("says so when it cannot compare, instead of passing", rc==2 and "git fetch" in err, err[:200])
    p = subprocess.run([sys.executable,GUARD],input="not json",capture_output=True,text=True)
    check("malformed payload never blocks", p.returncode==0)

print("the real configuration")
repo = os.path.dirname(os.path.dirname(HERE))
with open(os.path.join(HERE,"agent-map.json")) as f: rules = json.load(f)["rules"]
for r in rules:
    check(f"{r['agent']} exists", os.path.exists(os.path.join(repo,".claude","agents",r["agent"]+".md")))
with open(os.path.join(repo,".claude","settings.json")) as f: settings = f.read()
check("the hook is wired in settings.json", "hooks/agent_guard.py" in settings)

print()
if FAILURES:
    print(f"{len(FAILURES)} FAILED: {FAILURES}"); sys.exit(1)
print("all tests passed")
