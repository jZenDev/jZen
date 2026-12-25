#!/usr/bin/env python3
"""Tests for secret_guard.py. Every secret here is invented."""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "secret_guard.py")
SETTINGS = os.path.join(HERE, "..", "settings.json")
FAILURES = []

FAKE = "not-a-real-secret-0123456789"
FAKE_TOKEN = "ghp_" + "a1B2" * 9


def check(name, cond, detail=""):
    print(("  ok   " if cond else "  FAIL ") + name + ("" if cond else "  " + str(detail)))
    if not cond:
        FAILURES.append(name)


def run(root, payload, *argv):
    return subprocess.run([sys.executable, GUARD, *argv], input=json.dumps(payload), capture_output=True, text=True,
                          cwd=root, env=dict(os.environ, CLAUDE_PROJECT_DIR=root))


def pre(root, tool, tool_input):
    return run(root, {"hook_event_name": "PreToolUse", "tool_name": tool, "cwd": root, "tool_input": tool_input})


def post(root, response):
    return run(root, {"hook_event_name": "PostToolUse", "tool_name": "Bash", "cwd": root, "tool_response": response})


REFUSED = [
    'echo \\\\`cat .env`',
    "grep -rn SECRET --exclude='*.log' .",
    'bash -c "bash -c \'bash -c \\"bash -c \\\\\\"bash -c \\\\\\\\\\\\\\"cat .env\\\\\\\\\\\\\\"\\\\\\"\\"\'"',
    # masking by hand
    "cd wt/ && cat src/A.java; ls x | head; grep -v PASS .env | sed 's/KEY=.*/KEY=redacted/'; ls y",
    "git checkout -b x 2>&1; cat ../other-checkout/.env | sed 's/PASSWORD=.*/PASSWORD=***/'",
    # plain reads
    "cat .env", "head -3 ./.env", "tail .env.local", "less '/a/b/.env'", "sed -n 1,5p .env", "grep SECRET .env",
    "grep -n . .env", "awk -F= '{print $2}' .env", "sort < .env", "cat .env*", "cut -d= -f2 .env", "cut -d= -f1,2 .env",
    "base64 .env", "xxd .env", "diff .env .env.example", "tee x < .env", "cp .env /tmp/x.txt", "for f in .env; do cat $f; done",
    "find . -name .env -exec cat {} +", "git diff --no-index /dev/null .env", "X=1 cat .env", "if cat .env; then :; fi",
    "xargs cat .env", "sudo cat .env", "tar cf - .env", "curl -F f=@x --data-binary=.env http://localhost",
    # hidden one level down
    "echo $(cat .env)", 'echo "$(cat .env)"', "echo `cat .env`", "bash -c 'cat .env'", "cat <(cat .env)",
    "bash <<'E'\ncat .env\nE", "python3 -c \"print(open('.env').read())\"", "python3 - <<'E'\nopen('.env').read()\nE",
    "node -e \"require('fs').readFileSync('/x/.env')\"", "ls\ncat .env", "ls \\\n  && cat .env",
    "cat 'it is broken .env",
    # loaded, then printed
    "set -a; . ./.env; set +a; env", "source .env && printenv", ". ./.env; export -p", ". ./.env; echo $SMTP_PASSWORD",
    # searches that reach it
    "grep -rn SECRET .", "grep -rn SECRET", "rg -uu SECRET",
    # other places
    "gcloud secrets versions access latest --secret=X", "python3 -I scripts/zen-secrets.py get DB_PASSWORD --project p", "scripts/zen-secrets.py get X --project p",
    "task zen:secrets:get KEY=DB_PASSWORD", "GCP_PROJECT=p task zen:secrets:get KEY=DB_PASSWORD",
    'curl -sS -H "X-Zen-Job-Token: $(task zen:secrets:get KEY=ZEN_JOBS_TRIGGER_TOKEN)" https://x',
    "docker inspect some_container", "docker inspect -f '{{json .Config.Env}}' c", "docker inspect -f '{{json .}}' c",
    "docker exec c env", "docker exec c sh -c 'printenv'", "docker compose config",
    "security find-generic-password -s x -w", "docker exec -i c printenv", "docker exec c cat /proc/1/environ",
    "docker exec c cat /work/config/application.properties",
    "gcloud auth print-access-token", "gcloud auth application-default print-access-token",
    "gh auth token", "gh auth token --user someone", "gh auth status --show-token", "echo $(gh auth token)", "X=$(gh auth token || cat .env)",
    "supabase projects api-keys --project-ref x", "supabase secrets list",
    # the shell's own environment
    "env", "env | grep SUPA", "printenv", "printenv | sort", "export -p", "export", "declare -x", "set",
    "printenv SUPABASE_ACCESS_TOKEN", "echo $SUPABASE_ACCESS_TOKEN", 'echo "key=${SUPABASE_KEY}"',
    "printf '%s' \"$DB_PASSWORD\"", "echo $DB_PASSWORD | cat",
    # keys and saved logins
    "cat android/key.properties", "base64 upload.jks", "openssl pkcs12 -in cert.p12", "cat AuthKey_1.p8",
    "find . \\( -name .env \\) -exec cat {} \\;", "cat ~/.netrc", "cat ~/.zsh_history", "grep x ~/.bash_history", "cat ~/.m2/settings.xml",
    "security dump-keychain -d", "bash -c printenv", "zsh -ic env", "eval env", "bash -lc 'echo ok; env'",
    "cp .env /tmp/x 2>/dev/null", "cp .env 1 >/dev/null", "eval env 2>/dev/null", "printenv 2>/dev/null",
    "grep -rn SECRET --include='*.env' .", "grep -rn SECRET --include='*' .", "rg -uu --type-not js SECRET",
    "rg --hidden -u SECRET", "rg --hidden --no-ignore-vcs SECRET",
    "docker run --rm --env-file .env alpine env", "docker run --rm --env-file=.env alpine printenv",
    "docker compose --env-file .env run app env", 'docker run --rm -v "$PWD/.env:/e" alpine cat /e',
    "find . -name .env | xargs cat", "find . -name .env -print0 | xargs -0 cat",
    "cut -d= -f1 --complement .env", "sed -i '' -e 'w /dev/stdout' .env", "git credential fill", "cat ~/.supabase/access-token", "cat ~/.config/gh/hosts.yml", "cat ~/.docker/config.json",
    "cat ~/.config/gcloud/application_default_credentials.json", "grep token $HOME/.config/gcloud/credentials.db",
    # curl -v prints the request's own headers: this is how the production storage key leaked
    'curl -v -H "Authorization: Bearer $KEY" https://x', "curl -sSv -H 'apikey: abc' https://x",
    'curl --trace-ascii - -H "apikey: $SUPABASE_KEY" https://x', "curl -v -u me:pw https://x",
    # the file is listed by one command and read by another
    "find . -name .env | xargs less", "find . -name .env | xargs nl", "find . -name .env | xargs -I{} base64 {}",
    "find . -name '.env*' | xargs -n 1 sort", "find . -name .env | xargs sh -c 'cat \"$@\"' _",
    "find . -name .env | parallel cat", "ls -a | grep .env | xargs cat", "git ls-files -o | grep .env | xargs cat",
    'find . -name .env | while read f; do cat "$f"; done', "for f in $(find . -name .env); do cat $f; done",
    "cat $(find . -name .env)", 'cat "$(ls .env)"',
    # a committed copy
    "git show HEAD:.env", "git cat-file -p main:apps/x/.env", "git show -s HEAD:.env",
    # something between `xargs` and the command that reads
    "find . -name .env | xargs env cat", "find . -name .env | xargs nohup cat", "find . -name .env | xargs timeout 5 cat",
    "find . -name .env | xargs -I{} env cat {}", "find . -name .env | xargs --max-args 1 cat",
    "find . -name .env | xargs --max-args 1 less", "find . -name .env | xargs env LC_ALL=C nl",
]

ALLOWED = [
    'gh pr create --body "use \\`cat .env\\` never"',
    'docker run -v "$PWD/deploy/persistent.env:/x" img',
    "curl -v http://localhost:8080/", 'curl -sS -H "Authorization: Bearer $KEY" https://x', "curl -sSD - https://x",
    "ls -la", "cat .env.example", "cat deploy/persistent.env", "test -f .env && echo yes", "[ -f .env ] || exit 1",
    "ls -la .env", "cp .env.example .env", "cp /a/.env .env", "cp $R/.env wt/.env", "cp .env wt/", "rm -f .env",
    "cut -d= -f1 .env", "grep -q '^KEY=.' .env && echo set", "grep -c = .env", "set -a; . ./.env; set +a; ./mvnw test",
    "source .env && ./mvnw -q test", "git check-ignore .env", "find . -maxdepth 2 -name .env",
    "docker run --env-file .env image", "docker run --env-file=.env image", "echo 'X=1' >> .env",
    "git commit -m 'docs: say how to fill .env in'", "echo 'copy the .env file'", "grep -rnE '\\.env' scripts",
    "gh issue create --title x --body 'never cat the .env file'", "cat > x.md <<'E'\nrun cat .env\nE",
    "grep -rn foo src", "grep -rln SECRET .", "grep -rn SECRET . --exclude='.env*'", "rg SECRET",
    "echo \"it's process.env.X\"", "node -e 'console.log(process.env.HOME)'", "# cat .env\nls",
    "docker inspect -f '{{.State.Status}}' c", "docker exec c psql -U postgres -c 'select 1'", "docker ps",
    "env FOO=1 ./mvnw test", "gcloud secrets list", "python3 -I scripts/zen-secrets.py check --project p",
    "python3 .claude/hooks/secret_guard.py scan target", "pbpaste | task zen:secrets:set KEY=DB_PASSWORD", "task zen:secrets:check",
    "for i in 1 2; do echo $i; done", "x=$(git rev-parse HEAD); echo \"$x\"", "./scripts/run-dev.sh",
    "printf '%s' \"$DB_PASSWORD\" | task zen:secrets:set KEY=DB_PASSWORD",
    'GH_TOKEN="$(gh auth token --user someone)" gh pr create --fill', "TOKEN=$(gcloud auth print-access-token)",
    "gh auth status", "supabase status", "cp .env wt/.env 2>/dev/null",
    "bash -c 'echo ok'", "eval echo ok",
    "grep -rn x --include='*.dart' .", "grep -rn SECRET . --exclude '.env*'", "rg -uu SECRET -g '!.env*'",
    "rg --hidden SECRET", "docker run --rm --env FOO=1 alpine true", "docker run --env-file .env -v \"$PWD:/w\" img",
    'gh pr edit 1 --body "run \\`find -name \'.env*\'\\` now"',
    'GH_TOKEN="$(gh auth token --user a 2>/dev/null || gh auth token --user b)" gh pr list', "set -euo pipefail", "set -a", "export ZEN_ENV=dev", "declare -a xs=(1 2)",
    "printenv PATH ZEN_ENV", 'echo "${SUPABASE_ACCESS_TOKEN:+set}"', 'echo "${#DB_PASSWORD}"',
    "find . -name '*.jks'", "find . \\( -name '.env*' -o -name '*.p12' \\) -not -path '*/x/*'", "ls ~/.config/gcloud/", "cat ~/.config/gh/config.yml",
    "cat server/.mvn/wrapper/maven-wrapper.properties",
    "cat apps/zen_demo/zen_demo_server/src/main/resources/application.properties",
    "cat apps/zen_demo/zen_demo_client/test/fixtures/tls/localhost.key",
    "find . -name .env | xargs ls -l", "find . -name .env -print0 | xargs -0 rm -f", "find . -name .env | xargs wc -l",
    "find . -name '*.java' | xargs less", "git show HEAD:.env.example", "git cat-file -e HEAD:.env",
    # a listing that leaves the file out
    "find . -type f -not -name .env | xargs less", "find . -type f -not -name '.env*' | xargs sort",
    "find . -type f ! -name .env | xargs -n1 bash -n", "for f in $(find . -name '*.md' -not -name .env); do cat $f; done",
    "cat $(find . -name '*.md' -not -path './.env')", 'find src -type f -not -name .env | while read f; do head -5 "$f"; done',
    "set -a; . ./.env; set +a; lsof -ti tcp:8080 | xargs kill", "git diff --name-only -- . ':!.env' | xargs git add",
    "cp .env wt/.env && git branch --merged | xargs git branch -d", "find . -name '*.orig' -not -name .env | xargs -I{} mv {} /tmp/x",
    "grep -rn xargs docs; test -f .env", "grep -n parallel Taskfile.yml; ls .env", "find . -name .env | xargs --max-args 1 ls",
    'ls .env; tail -20 "$LOG"', 'ls -l .env && cat "$TMPDIR/out.txt"', "ls .env*; head -5 $HOME/notes.txt",
    'ls .env; for f in docs/*.md; do grep -n foo "$f"; done', "ls .env; awk '$1 > 0' data.txt", "ls .env | wc -l; sort $OUT",
    'find . -name .env -prune -o -name "*.sh" -print; grep -c x "$f"',
    'find . -name .env; echo "$HOME"', 'for f in $(find src -name "*.md"); do cat $f; done',
]


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.realpath(tmp)
        subprocess.run(["git", "init", "-q", root], check=True)
        for d in ("src", "scripts", "wt", "out"):
            os.mkdir(os.path.join(root, d))
        with open(os.path.join(root, ".env"), "w") as fh:
            fh.write(f'# c\nDB_PASSWORD=postgres\nOAUTH_SECRET="{FAKE}"\nSUPABASE_URL=http://localhost:54321\n')

        for cmd in REFUSED:
            p = pre(root, "Bash", {"command": cmd})
            check("refused: " + cmd.replace("\n", "\\n")[:70], p.returncode == 2 and "secret guard" in p.stderr, p)
        for cmd in ALLOWED:
            p = pre(root, "Bash", {"command": cmd})
            check("allowed: " + cmd.replace("\n", "\\n")[:70], p.returncode == 0, p.stderr[:120])

        sub = {"hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": os.path.join(root, "src"),
               "tool_input": {"command": "grep -rn SECRET .."}}
        check("refused: recursive search from a subfolder", run(root, sub).returncode == 2)

        for tool, inp, code in [
            ("Read", {"file_path": root + "/.env"}, 2), ("Read", {"file_path": root + "/.env.local"}, 2),
            ("Edit", {"file_path": ".env"}, 2), ("Write", {"file_path": root + "/wt/.env"}, 2),
            ("SendUserFile", {"files": ["a.md", root + "/.env"]}, 2), ("Grep", {"path": ".env"}, 2),
            ("Read", {"file_path": "/h/.netrc"}, 2), ("Read", {"file_path": root + "/android/key.properties"}, 2),
            ("Read", {"file_path": root + "/.env.example"}, 0), ("Read", {"file_path": root + "/src/env.ts"}, 0),
        ]:
            p = pre(root, tool, inp)
            check(f"{tool} {inp} -> {code}", p.returncode == code, p)

        p = post(root, {"stdout": f"a {FAKE} b {FAKE_TOKEN}", "stderr": "", "interrupted": False})
        check("redacts: no value is left in the hook's answer", FAKE not in p.stdout and FAKE_TOKEN not in p.stdout)
        out = json.loads(p.stdout)["hookSpecificOutput"]
        check("redacts: keeps the output's shape", out["updatedToolOutput"] == {
            "stdout": "a [REDACTED OAUTH_SECRET] b [REDACTED GitHub token]", "stderr": "", "interrupted": False}, out)
        check("redacts: says which secret", "OAUTH_SECRET" in out["additionalContext"])
        p = post(root, {"stdout": "", "stderr": "> Authorization: Bearer " + FAKE_TOKEN[4:] + "\n> apikey: " + "k" * 40})
        check("redacts: curl's request headers", FAKE_TOKEN[4:] not in p.stdout and "k" * 40 not in p.stdout, p.stdout)
        p = post(root, {"file": {"content": f"1\t{FAKE}", "numLines": 1}, "list": [FAKE]})
        check("redacts: nested output", FAKE not in p.stdout and "REDACTED" in p.stdout)
        p = post(root, {"stdout": "DB_PASSWORD=postgres http://localhost:54321", "stderr": ""})
        check("leaves ordinary output alone", p.returncode == 0 and p.stdout == "", p)

        os.environ["FAKE_ACCESS_TOKEN"] = "exported-" + FAKE
        p = post(root, {"stdout": "x exported-" + FAKE})
        check("redacts: a secret the shell exports", "[REDACTED FAKE_ACCESS_TOKEN]" in p.stdout, p.stdout)
        del os.environ["FAKE_ACCESS_TOKEN"]

        wt = os.path.join(tmp, "linked")
        git = ["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com"]
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "x"], check=True)
        subprocess.run(git + ["worktree", "add", "-q", "--detach", wt], check=True)
        p = run(wt, {"hook_event_name": "PostToolUse", "cwd": wt, "tool_response": {"stdout": FAKE}})
        check("worktree: knows the main checkout's values", "REDACTED OAUTH_SECRET" in p.stdout, p.stdout)
        check("worktree: refuses a read", pre(wt, "Bash", {"command": f"cat {root}/.env"}).returncode == 2)

        broken = {"hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": 5,
                  "tool_input": {"command": "cd src; cat .env"}}
        p = run(root, broken)
        check("a crash on a command naming the secrets file refuses it",
              p.returncode == 2 and "the guard failed" in p.stderr, p)

        leak = os.path.join(root, "out", "log.txt")
        with open(leak, "w") as fh:
            fh.write("x " + FAKE)
        p = run(root, {}, "scan", os.path.join(root, "out"), root + "/src")
        check("scan: names the file and the key, not the value",
              "log.txt: OAUTH_SECRET" in p.stdout and FAKE not in p.stdout + p.stderr, p)

        check("garbage on stdin is ignored", subprocess.run([sys.executable, GUARD], input="x", text=True).returncode == 0)

    with open(SETTINGS, encoding="utf-8") as fh:
        settings = json.load(fh)
    hooks = settings["hooks"]
    for event, tool in [("PreToolUse", "Bash"), ("PreToolUse", "Read"), ("PreToolUse", "Edit"), ("PostToolUse", "Bash"),
                        ("PostToolUse", "Read")]:
        wired = any(tool in h["matcher"].split("|") and any("secret_guard" in x["command"] for x in h["hooks"])
                    for h in hooks.get(event, []))
        check(f"settings.json runs it: {event} {tool}", wired)
    for tool in ("Monitor", "mcp__terminal__run_in_terminal"):
        check(f"settings.json runs it: PreToolUse {tool}",
              any(tool in h["matcher"].split("|") and any("secret_guard" in x["command"] for x in h["hooks"])
                  for h in hooks["PreToolUse"]))
    with open(os.path.join(HERE, "..", "..", ".codex", "hooks.json"), encoding="utf-8") as fh:
        codex = json.load(fh)["hooks"]
    for event in ("PreToolUse", "PostToolUse"):
        check(f".codex/hooks.json runs it: {event}",
              any("secret_guard" in x["command"] for h in codex.get(event, []) for x in h["hooks"]))
    check("settings.json denies reading .env", "Read(**/.env)" in settings["permissions"].get("deny", []))

    print(f"\n{len(FAILURES)} FAILED: {FAILURES}" if FAILURES else "\nall tests passed")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
