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
def background(agent, ident, brief="Review fix/code", done=True):
    events = [use("Agent", ident, subagent_type=agent, description="d", prompt=brief),
              result(ident, f"Async agent launched successfully.\nagentId: agent{ident} (internal)")]
    return events + ([note(ident)] if done else [])
def both(prefix="a", brief="Review fix/code"):
    return background("jzen-reviewer", prefix+"1", brief) + background("docs-pass", prefix+"2", brief)
def resumed(agent_id, ident, message="look again", done=True):
    events = [use("SendMessage", ident, to=agent_id, message=message), result(ident, '{"success":true}')]
    return events + ([note(ident)] if done else [])
def hook(root, events, tool, inp, cwd=None, ident="b1"):
    tp = os.path.join(root, ".git", "t.jsonl")
    with open(tp,"w") as f:
        for e in events: f.write(json.dumps(e)+"\n")
    payload = {"hook_event_name":"PreToolUse","tool_name":tool,"cwd":cwd or root,"tool_use_id":ident,
               "session_id":"s","transcript_path":tp,"tool_input":inp}
    p = subprocess.run([sys.executable,GUARD],input=json.dumps(payload),capture_output=True,text=True)
    return p.returncode, p.stderr
def record(root, events):
    """What the hook does as each of these agents starts."""
    for i, e in enumerate(events):
        for b in (e.get("message") or {}).get("content") or []:
            if b.get("type") == "tool_use":
                rc, err = hook(root, events[:i], b["name"], b["input"], ident=b["id"])
                check("starting an agent is never blocked", rc == 0 and not err, err[:300]) if rc or err else None
def run(root, cmd, events, cwd=None, recorded=False):
    """`recorded`: the agents started earlier, so what they saw is already on record."""
    if not recorded: record(root, events)
    return hook(root, events, "Bash", {"command": cmd}, cwd)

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
    rc,err = run(root, CREATE, [use("Agent","a1",subagent_type="jzen-reviewer",prompt="fix/code"),
                                result("a1","Agent type 'jzen-reviewer' not found",True)]+background("docs-pass","a2"))
    check("a failed launch does not count", rc==2 and "jzen-reviewer" in err)
    rc,err = run(root, CREATE, [use("Agent","a1",subagent_type="jzen-reviewer",prompt="fix/code"),
                                result("a1","approve")]+background("docs-pass","a2"))
    check("a foreground run counts", rc==0, err[:200])
    rc,err = run(root, CREATE, background("jzen-reviewer","a1",done=False)+[note("a1","failed")]+background("docs-pass","a2"))
    check("a run that ended in failure does not count", rc==2)

    print("a run belongs to the branch its brief names")
    for brief in ("review PR 300 on branch fix/other", "review the current branch",
                  "review fix/code-style", "review old-fix/code", "review fix/code/two", "read fix/code.md"):
        rc,err = run(root, CREATE, both(brief=brief))
        check(f"{brief!r} does not count", rc==2, err[:200])
    for brief in ("range origin/main...fix/code", "branch `fix/code`.", "origin/fix/code, issue #3"):
        rc,err = run(root, CREATE, both(brief=brief))
        check(f"{brief!r} counts", rc==0, err[:200])

    print("code that came after the review")
    JAVA = "server/zen-core/src/main/java/A.java"
    def lines(n, tag): return "".join(f"{tag} {i}\n" for i in range(n))
    def commit(msg): g("add","-A"); g("commit","-qm",msg)
    def branch_with(name, n):
        g("checkout","-q","-b",name,"origin/main"); write(JAVA, lines(n, "reviewed")); commit("work")
        events = both(brief=f"Review {name}"); record(root, events)
        return events
    ev = branch_with("fix/more", 40)
    rc,err = run(root, CREATE, ev, recorded=True)
    check("an unchanged branch passes", rc==0, err[:300])
    write(JAVA, lines(40,"reviewed")+lines(30,"fix")); commit("fix the findings")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("30 lines of fixes pass", rc==0, err[:300])
    write("docs/new.md", lines(300,"text")); commit("documents")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("files no agent reviews do not add up", rc==0, err[:300])
    write("server/B.java", "one more\n"); commit("more")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("the 31st line asks again", rc==2 and "31 changed lines came after" in err, err[:400])
    rc,err = run(root, CREATE, ev+background("docs-pass","a3","Docs for fix/more"), recorded=True)
    check("a run without a record does not count", rc==2, err[:300])
    again = ev+resumed("agenta1","m1")
    record(root, again[len(ev):]); hook(root, ev, "SendMessage", {"to":"agenta1","message":"look again"}, ident="m1")
    rc,err = run(root, CREATE, again, recorded=True)
    check("sending the reviewer back settles the reviewer only",
          rc==2 and "`docs-pass`" in err and "`jzen-reviewer`" not in err, err[:300])
    hook(root, again, "SendMessage", {"to":"agenta2","message":"look again"}, ident="m2")
    rc,err = run(root, CREATE, again+resumed("agenta2","m2",done=False), recorded=True)
    check("not before it has answered", rc==2 and "`docs-pass`" in err, err[:300])
    rc,err = run(root, CREATE, again+resumed("agenta2","m2"), recorded=True)
    check("and passes when both have looked again", rc==0, err[:300])
    rc,err = hook(root, ev, "SendMessage", {"to":"some-session","message":"fix/more"}, ident="m3")
    check("a message to another session records nothing", rc==0 and not err
          and not os.path.exists(os.path.join(root,".git","claude-agent-guard","runs","m3.json")), err)

    for start in ("background", "foreground"):
        for back in ("background", "foreground"):
            name = f"fix/{start[0]}{back[0]}"
            g("checkout","-q","-b",name,"origin/main"); write(JAVA, lines(5,"reviewed")); commit("work")
            ev = []
            for agent, i in (("jzen-reviewer","1"),("docs-pass","2")):
                ev += background(agent, "a"+i, f"Review {name}") if start == "background" else [
                    use("Agent","a"+i,subagent_type=agent,description="d",prompt=f"Review {name}"),
                    result("a"+i, f"approve; quoting agentId: wrong\nagentId: agenta{i} (use SendMessage with to: 'agenta{i}')")]
            record(root, ev)
            write(JAVA, lines(60,"reviewed")); commit("more")
            rc,_ = run(root, CREATE, ev, recorded=True)
            for i in ("1","2"):
                hook(root, ev, "SendMessage", {"to":"agenta"+i,"message":"look again"}, ident="r"+i)
                ev += resumed("agenta"+i, "r"+i) if back == "background" else [
                    use("SendMessage","r"+i,to="agenta"+i,message="look again"),
                    result("r"+i,"Resumed agent. Its final report follows this JSON: approve")]
            rc2,err = run(root, CREATE, ev, recorded=True)
            check(f"started in the {start}, sent back in the {back}", (rc, rc2) == (2, 0), (rc, rc2, err[:300]))

    g("checkout","-q","-b","fix/small","origin/main"); write(JAVA, "one\n"); commit("small")
    rc,err = run(root, CREATE, both(brief="fix/small"), recorded=True)
    check("a small branch without a record blocks too", rc==2 and "no record" in err, err[:300])
    ev = both(prefix="j", brief="fix/small"); record(root, ev)
    with open(os.path.join(root,"server/x.jar"),"wb") as f: f.write(bytes(range(256)))
    commit("jar")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("a new binary file is new work", rc==2 and "changed lines came after" in err, err[:300])
    ev = both(prefix="k", brief="fix/small"); record(root, ev)
    rc,err = run(root, CREATE, ev, recorded=True)
    check("until it was looked at", rc==0, err[:300])

    ev = branch_with("fix/removal", 40)
    g("checkout","-q","--detach","origin/main"); write("server/Old.java", lines(50,"old")); commit("old code")
    g("update-ref","refs/remotes/origin/main","HEAD")
    g("checkout","-q","fix/removal"); g("merge","-q","--no-edit","origin/main")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("merging main in is not new work", rc==0, err[:300])
    g("rm","-q","server/Old.java"); g("commit","-qm","remove")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("deleting reviewed-by-nobody code is", rc==2 and "50 changed lines" in err, err[:300])
    g("reset","-q","--hard","HEAD~2"); g("rebase","-q","origin/main")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("a rebase is not new work", rc==0, err[:300])
    write("server/Copy.java", lines(40,"reviewed")); commit("copy")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("a copy of reviewed lines is new", rc==2 and "40 changed lines" in err, err[:300])
    g("reset","-q","--hard","HEAD~1")
    write("server/odd \u0456.sql", "-- a/looks like a header\n"*31); commit("odd")
    rc,err = run(root, CREATE, ev, recorded=True)
    check("odd names and header-like lines are counted", rc==2 and "31 changed lines" in err, err[:300])
    g("checkout","-q","--detach","origin/main"); g("reset","-q","--hard","main"); g("update-ref","refs/remotes/origin/main","main")
    g("checkout","-q","fix/code")

    print("which files call for it")
    g("checkout","-q","docs/only")
    rc,err = run(root, CREATE, [])
    check("a docs-only branch passes", rc==0, err[:200])
    rc,err = run(root, "gh pr create --head fix/code --fill", [])
    check("--head decides the branch", rc==2 and "`fix/code`" in err, err[:200])
    rc,err = run(root, "gh pr create --head=fix/code --fill", [])
    check("--head= too", rc==2)
    g("update-ref","refs/remotes/origin/fix/pushed","fix/code")
    rc,err = run(root, "gh pr create --head fix/pushed", [])
    check("a head that exists only on the remote is compared there", rc==2 and "jzen-reviewer" in err, err[:200])
    for head in ("B=fix/code; gh pr create --head \"$B\"", "gh pr create -Hfix/code"):
        rc,err = run(root, head, [])
        check(f"reads the branch from {head!r}", rc==2 and "`fix/code`" in err, err[:200])
    rc,err = run(root, 'gh pr create --head "$(git branch --show-current)"', [])
    check("asks for a literal head when it cannot know it", rc==2 and "literally" in err, err[:200])
    rc,err = run(root, "gh pr create --head fix/nowhere", [])
    check("an unknown head blocks instead of passing", rc==2 and "git fetch" in err, err[:200])
    g("checkout","-q","feature/admin")
    rc,err = run(root, CREATE, [])
    check("an admin page also suggests the browser check", rc==2 and "visual-verify" in err, err[:300])
    rc,err = run(root, CREATE, both(brief="feature/admin"))
    check("which never blocks by itself", rc==0, err[:200])

    print("the escape hatch")
    rc,_ = run(root, 'SKIP_AGENTS="dependency bump only" gh pr create --fill', [])
    check("a stated reason passes", rc==0)
    rc,_ = run(root, 'SKIP_AGENTS="dependency bump only" GH_TOKEN="$(gh auth token)" gh pr create --fill', [])
    check("with another assignment in between", rc==0)
    for bad in ("SKIP_AGENTS=1", 'SKIP_AGENTS=""', 'SKIP_AGENTS="<reason>"', "SKIP_AGENTS='a real reason'; "):
        rc,_ = run(root, f"{bad} {CREATE}", [])
        check(f"{bad} does not skip", rc==2)
    for text in ('--body "Adds the SKIP_AGENTS=<reason> prefix"', "--title 'SKIP_AGENTS=dependency-bump'"):
        rc,_ = run(root, f"gh pr create {text}", [])
        check(f"a mention in {text.split()[0]} does not skip", rc==2)

    print("finding the command")
    for cmd in ('export GH_TOKEN="$(gh auth token)"; git push -u origin x && gh pr create --title "a b"',
                'git commit -m "Don\'t skip" && gh pr create --title "It\'s done"',
                'URL="$(gh pr create --fill)"', "gh pr new --fill", "timeout 60 gh pr create --fill", "gh -R o/r pr create --fill",
                "gh pr \\\n  create --fill", "if true; then gh pr create --fill; fi",
                "gh pr create --body \"$(cat <<'EOF'\nIt's here\nEOF\n)\""):
        rc,_ = run(root, cmd, [])
        check(f"sees {cmd!r}", rc==2)
    for cmd in ("gh pr view 3", 'echo "gh pr create"', "cat > b.md <<'EOF'\ngh pr create\nEOF", "gh pr create --help",
                'git commit -m "Block \\"gh pr create\\" early"', "ls #; gh pr create --fill", "rg 'gh pr create' ."):
        rc,err = run(root, cmd, [])
        check(f"ignores {cmd!r}", rc==0, err[:120])
    with tempfile.TemporaryDirectory() as elsewhere:
        rc,_ = run(root, f"cd {root} && {CREATE}", [], cwd=elsewhere)
        check("follows a cd to the repository", rc==2)
        rc,err = run(root, f'W={root}; cd "$W" && {CREATE}', [], cwd=elsewhere)
        check("follows a cd through a variable", rc==2 and "jzen-reviewer" in err, err[:200])
        rc,err = run(root, f'cd "$(mktemp -d)" && {CREATE}', [], cwd=root)
        check("says so when it cannot follow the cd", rc==2 and "literal path" in err, err[:200])
        for cmd in (f'cd "$(mktemp -d)"; cd {root} && {CREATE}', f"cd - ; cd {root}; {CREATE}",
                    f"(cd {elsewhere} && ls); {CREATE}", f'X=$(cd "$(dirname y)" && pwd); {CREATE}',
                    f"echo $((1 + 2)); (ls; (cd {elsewhere})); {CREATE}"):
            rc,err = run(root, cmd, [])
            check(f"judges the right directory in {cmd.replace(root,'R').replace(elsewhere,'E')!r}",
                  rc==2 and "jzen-reviewer" in err, err[-200:])
        rc,err = run(root, f'cd "$(mktemp -d)"; cd {root}; ls', [])
        check("an unrelated command with the same cds passes", rc==0 and not err, err[-200:])
        rc,_ = run(root, CREATE, [], cwd=elsewhere)
        check("ignores a directory that is not a repository", rc==0)

    print("robustness")
    amap = os.path.join(root,".claude","hooks","agent-map.json")
    for broken in ("{not json", '{"rules": 3}', "{}", '{"rules": [], "recheck_lines": "x"}'):
        with open(amap,"w") as f: f.write(broken)
        rc,err = run(root, CREATE, [])
        check(f"a broken map {broken!r} blocks instead of passing", rc==2 and "agent-map.json" in err, err[-200:])
    shutil.copy(os.path.join(HERE,"agent-map.json"), amap)
    g("update-ref","-d","refs/remotes/origin/main")
    rc,err = run(root, CREATE, [])
    check("says so when it cannot compare, instead of passing", rc==2 and "git fetch" in err, err[:200])
    p = subprocess.run([sys.executable,GUARD],input="not json",capture_output=True,text=True)
    check("malformed payload never blocks", p.returncode==0)
    rc,err = run(root, "gh pr create " + "$(" * 5000, [])
    check("a command it cannot parse blocks instead of crashing", rc==2 and "could not parse" in err, err[-200:])

print("the real configuration")
repo = os.path.dirname(os.path.dirname(HERE))
with open(os.path.join(HERE,"agent-map.json")) as f: rules = json.load(f)["rules"]
for r in rules:
    check(f"{r['agent']} exists", os.path.exists(os.path.join(repo,".claude","agents",r["agent"]+".md")))
with open(os.path.join(repo,".claude","settings.json")) as f: settings = f.read()
wired = [h["matcher"] for h in json.loads(settings)["hooks"]["PreToolUse"]
         if any("hooks/agent_guard.py" in x["command"] for x in h["hooks"])]
check("the hook is wired for commands and for agents", {"Bash", "Agent|Task|SendMessage"} <= set(wired), wired)

print()
if FAILURES:
    print(f"{len(FAILURES)} FAILED: {FAILURES}"); sys.exit(1)
print("all tests passed")
