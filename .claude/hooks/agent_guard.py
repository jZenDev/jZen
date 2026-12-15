#!/usr/bin/env python3
"""Summon the project's subagents at the moment they are due.

A subagent nobody remembers is a subagent nobody runs: `visual-verify` sat in
.claude/agents/ for months and no jZen session ever called it. Neither the user
nor the model should have to know these names, so the trigger is the one command
every change passes through.

This is a PreToolUse hook. Its main moment is `gh pr create`. It works out which files the branch
changes, reads .claude/hooks/agent-map.json for the agents those files call for,
and looks in the session transcript for a finished run of each. If one is
missing it blocks, and the reason it hands back tells Claude to run the agent
now, without asking the user to name or approve it.

What counts as a run:

  * it finished -- a background agent that was only launched does not count;
  * it belongs to this branch -- its brief names it. A review of some other
    branch or PR, in the same session, says nothing about this one;
  * it saw this code. When an agent starts, or is sent back to work with
    SendMessage, the hook records the changed lines of the branch its brief
    names. More than `recheck_lines` changed lines that no finished run saw mean
    the agent is due again. Fixing its findings stays below that; a new piece of
    work does not. The lines themselves are compared, so a rebase or a merge of
    main is not new work. Only commits count: the agents are given a branch.

A rule with `"required": false` never blocks by itself. It is mentioned when
something else does.

Escape hatch, for a dependency bump, a change already reviewed elsewhere, or a
user who said no: SKIP_AGENTS="<reason>" directly before `gh`. The reason must be
words, so that the skip can be read later.
"""

from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from collections import Counter

BASE = "origin/main"
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
ASSIGNMENT = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.S)
VARIABLE = re.compile(r"\$(?:\{(\w+)\}|(\w+))")
# Words that may stand before the command they run.
PREFIXES = {"env", "sudo", "nohup", "time", "command", "exec", "if", "then", "else", "do", "!", "{"}
MIN_REASON = 8
BINARY = "binary "
RECHECK_LINES = 30              # when agent-map.json does not say
KEEP_DAYS = 30                  # how long a record of a run outlives it
FOREGROUND_RESUME = "Resumed agent. Its final report follows"
HUNK = re.compile(r"@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@")
# Markers `lex` emits around a subshell or `$(...)`: a `cd` inside does not outlive it.
OPEN, CLOSE = ["\0("], ["\0)"]


def strip_heredocs(cmd: str) -> str:
    """Drop heredoc bodies: a PR body that mentions a command does not run it."""
    lines, out, i = cmd.split("\n"), [], 0
    while i < len(lines):
        out.append(lines[i])
        tags = [m.group(2) for m in HEREDOC.finditer(lines[i])]
        i += 1
        for tag in tags:
            while i < len(lines) and lines[i].strip() != tag:
                i += 1
            i += 1
    return "\n".join(out)


def lex(text: str, out: list[list[str]], i: int = 0, nested: bool = False) -> int:
    """Split shell text into simple commands, each a list of unquoted words.

    Only as much shell as telling an invocation from a mention takes: quotes,
    escapes, comments, separators, and `$(...)`, whose contents run and so are
    commands of their own. Returns the index after the part it read.
    """
    words: list[str] = []
    word: str | None = None
    depth = 0

    def end_word() -> None:
        nonlocal word
        if word is not None:
            words.append(word)
        word = None

    def end_command() -> None:
        nonlocal words
        end_word()
        if words:
            out.append(words)
        words = []

    def substitution(start: int) -> int:
        out.append(OPEN)
        after = lex(text, out, start + 2, True)
        out.append(CLOSE)
        return after

    n = len(text)
    while i < n:
        c = text[i]
        if c == "\\":
            if text[i + 1:i + 2] != "\n":              # an escaped newline joins the lines
                word = (word or "") + text[i + 1:i + 2]
            i += 2
        elif c == "'":
            j = text.find("'", i + 1)
            j = n if j < 0 else j
            word = (word or "") + text[i + 1:j]
            i = j + 1
        elif c == '"':
            word, i = word or "", i + 1
            while i < n and text[i] != '"':
                if text[i] == "\\":
                    word += text[i + 1:i + 2]
                    i += 2
                elif text.startswith("$(", i):
                    i = substitution(i)
                    word += "$(...)"
                else:
                    word += text[i]
                    i += 1
            i += 1
        elif text.startswith("$(", i):
            i = substitution(i)
            word = (word or "") + "$(...)"
        elif c == "#" and word is None:
            while i < n and text[i] != "\n":
                i += 1
        elif c in " \t":
            end_word()
            i += 1
        elif c == ")" and nested and depth == 0:
            end_command()
            return i + 1
        elif c in "()":
            end_command()
            out.append(OPEN if c == "(" else CLOSE)
            depth += 1 if c == "(" else -1
            i += 1
        elif c in ";|&\n`":
            end_command()
            i += 1
        else:
            word = (word or "") + c
            i += 1
    end_command()
    return i


def find_pr_command(cmd: str, cwd: str, verbs: tuple[str, ...] = ("create", "new")) -> dict | None:
    """The first `gh pr <verb>` the command runs: its arguments, environment and directory.

    `cwd` is None when a `cd` before it cannot be followed.
    """
    commands: list[list[str]] = []
    lex(strip_heredocs(cmd), commands)
    variables = dict(os.environ)
    where: str | None = cwd

    def expand(s: str) -> str:
        return VARIABLE.sub(lambda m: variables.get(m.group(1) or m.group(2), m.group(0)), s)

    outer: list[str | None] = []
    for words in commands:
        if words is OPEN:
            outer.append(where)
            continue
        if words is CLOSE:
            where = outer.pop() if outer else where
            continue
        env: dict[str, str] = {}
        i = 0
        while i < len(words):
            m = ASSIGNMENT.fullmatch(words[i])
            if m:
                env[m.group(1)] = m.group(2)
            elif words[i] == "timeout":
                i += 1                                  # and its duration
            elif words[i] not in PREFIXES:
                break
            i += 1
        rest = words[i:]
        if not rest or rest[0] == "export":
            exported = (ASSIGNMENT.fullmatch(w) for w in rest[1:])
            env.update({m.group(1): m.group(2) for m in exported if m})
            variables.update({k: expand(v) for k, v in env.items()})
            continue
        if rest[0] == "cd":
            target = os.path.expanduser(expand(rest[1])) if len(rest) > 1 else os.path.expanduser("~")
            path = os.path.join(where or "", target) if where or os.path.isabs(target) else ""
            where = path if path and os.path.isdir(path) else None
            continue
        if os.path.basename(rest[0]) != "gh":
            continue
        j, positional = 1, []
        while j < len(rest) and len(positional) < 2:
            if rest[j] in ("-R", "--repo"):
                j += 1
            elif not rest[j].startswith("-"):
                positional.append(rest[j])
            j += 1
        if positional[:1] == ["pr"] and len(positional) == 2 and positional[1] in verbs:
            args = [expand(a) for a in rest[j:]]
            if "--help" not in args and "-h" not in args:
                return {"verb": positional[1], "args": args, "env": env, "cwd": where}
    return None


def skip_reason(env: dict[str, str]) -> str | None:
    """The stated reason, or None when there is no skip or it says nothing."""
    reason = env.get("SKIP_AGENTS", "").strip()
    return reason if len(reason) >= MIN_REASON and not reason.startswith("<") else None


def option(args: list[str], *names: str) -> str | None:
    for i, arg in enumerate(args):
        if arg in names and i + 1 < len(args):
            return args[i + 1]
        for n in names:
            if n.startswith("--") and arg.startswith(n + "="):
                return arg[len(n) + 1:]
            if not n.startswith("--") and arg.startswith(n) and len(arg) > len(n):
                return arg[len(n):].lstrip("=")
    return None


def git(args: list[str], cwd: str) -> str | None:
    try:
        p = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True,
                           errors="replace", timeout=20)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def matches(rel: str, patterns: list[str]) -> bool:
    base = os.path.basename(rel)
    return any(fnmatch.fnmatch(rel, p) or fnmatch.fnmatch(base, p) for p in patterns)


def load_rules(root: str) -> tuple[list[dict], int] | None:
    """The rules ([] when the project has no map) and `recheck_lines`; None when the map is broken."""
    path = os.path.join(root, ".claude", "hooks", "agent-map.json")
    try:
        with open(path, encoding="utf-8") as fh:
            loaded = json.load(fh)
            rules, recheck = loaded["rules"], loaded.get("recheck_lines", RECHECK_LINES)
    except FileNotFoundError:
        return [], RECHECK_LINES
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if not isinstance(rules, list) or not isinstance(recheck, int):
        return None
    return [r for r in rules if isinstance(r, dict) and r.get("agent")], recheck


def governs(rule: dict, path: str) -> bool:
    return matches(path, rule.get("paths") or ["*"]) and not matches(path, rule.get("exempt") or [])


def due(rules: list[dict], files: list[str]) -> list[dict]:
    return [r for r in rules if any(governs(r, f) for f in files)]


def changed_lines(tip: str, cwd: str) -> dict[str, list[str]] | None:
    """Every line the branch adds or removes, as short hashes by file.

    A binary file has no lines to compare, so each version of one is a single entry: BINARY and its
    hash. `unseen` gives it the weight of a whole new piece of work.
    """
    diff = git(["-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--no-renames", "-U0", "--full-index",
                "--src-prefix=a/", "--dst-prefix=b/", f"{BASE}...{tip}"], cwd)
    if diff is None:
        return None
    files: dict[str, list[str]] = {}
    path, left = "", 0                  # `left`: lines still to come in this hunk
    blobs = ""
    for line in diff.split("\n"):
        if left and line[:1] in ("+", "-"):
            left -= 1
            if line[1:].strip():
                files.setdefault(path, []).append(hashlib.sha1(line.encode("utf-8", "replace")).hexdigest()[:12])
        elif line.startswith("index "):
            blobs = line.split(" ")[1]
        elif line.startswith("Binary files ") and line.endswith(" differ"):
            # "a/x and b/x"; /dev/null stands for the side that does not exist.
            old, _, new = line[len("Binary files "):-len(" differ")].rpartition(" and ")
            path = (old if new == "/dev/null" else new)[2:]
            files.setdefault(path, []).append(BINARY + blobs)
        elif line.startswith(("--- a/", "+++ b/")):
            path = line[6:].rstrip("\t")
        elif hunk := HUNK.match(line):
            left = sum(int(n) if n is not None else 1 for n in hunk.groups())
    return files


def unseen(rule: dict, now: dict[str, list[str]], records: list[dict[str, list[str]]], binary: int) -> int:
    """How many changed lines this rule governs that no recorded run saw; a binary file counts as `binary`."""
    def lines(files: dict[str, list[str]]) -> Counter:
        return Counter(h for path, hashes in files.items() if governs(rule, path) for h in hashes)

    seen: Counter = Counter()
    for record in records:
        seen |= lines(record)
    return sum(n * (binary if h.startswith(BINARY) else 1) for h, n in (lines(now) - seen).items())


def state_dir(cwd: str, *parts: str) -> str | None:
    """A directory every worktree of the repository shares, and git never tracks."""
    common = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd)
    return os.path.join(common, "claude-agent-guard", *parts) if common else None


def safe_name(ident: str) -> str:
    return re.sub(r"[^\w-]", "_", ident)[:120]


def save(path: str, data: dict) -> None:
    """Write whole or not at all: a half-written record would read as a broken one."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    temporary = f"{path}.{os.getpid()}"
    with open(temporary, "w", encoding="utf-8") as fh:
        json.dump(data, fh)
    os.replace(temporary, path)


def prune(folder: str) -> None:
    """Forget records that outlived their use, and the directories that held them."""
    for base, _, names in os.walk(folder, topdown=False):
        for path in (os.path.join(base, n) for n in names):
            if os.stat(path).st_mtime < time.time() - KEEP_DAYS * 86400:
                os.unlink(path)
        if base != folder and not os.listdir(base):
            os.rmdir(base)


def load(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def text_of(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(b.get("text", "") for b in content if isinstance(b, dict))
    return ""


def names_branch(brief: str, branch: str) -> bool:
    """Whether the brief names this branch, and not one whose name merely contains it."""
    return bool(re.search(r"(?:(?<![\w/-])|(?<=origin/)|(?<=refs/heads/))" + re.escape(branch)
                          + r"(?![\w/-]|\.\w)", brief))


def agent_runs(transcript: str) -> dict[str, dict]:
    """Every run of a subagent in this session: tool_use id -> agent, brief, whether it finished.

    A SendMessage to an agent is a run of its own, and its brief includes the first one.
    """
    runs: dict[str, dict] = {}
    launched: dict[str, str] = {}   # the harness's agent id -> the tool_use id that started it
    try:
        fh = open(transcript, encoding="utf-8", errors="replace")
    except OSError:
        return {}
    with fh:
        for line in fh:
            # Transcripts reach tens of megabytes; parse only lines that can matter.
            if not ('"Agent"' in line or '"Task"' in line or '"SendMessage"' in line
                    or "tool-use-id" in line or (runs and '"tool_result"' in line)):
                continue
            try:
                e = json.loads(line)
            except ValueError:
                continue
            kind = e.get("type")
            message = e.get("message")
            content = message.get("content") if isinstance(message, dict) else None

            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict):
                    continue
                if kind == "assistant" and b.get("type") == "tool_use":
                    inp = b.get("input") or {}
                    if b.get("name") in ("Agent", "Task"):
                        runs.setdefault(b.get("id"), {
                            "agent": inp.get("subagent_type"), "done": False, "resumed": False,
                            "brief": f"{inp.get('description')} {inp.get('prompt')}"})
                    elif b.get("name") == "SendMessage" and inp.get("to") in launched:
                        first = runs[launched[inp["to"]]]
                        runs.setdefault(b.get("id"), {
                            "agent": first["agent"], "done": False, "resumed": True,
                            "brief": f"{first['brief']} {inp.get('message')}"})
                elif kind == "user" and b.get("type") == "tool_result" and b.get("tool_use_id") in runs:
                    run, text = runs[b["tool_use_id"]], text_of(b.get("content"))
                    if b.get("is_error"):
                        continue
                    if run["resumed"]:                   # anything else was only delivered or queued
                        run["done"] = run["done"] or FOREGROUND_RESUME in text
                        continue
                    if idents := re.findall(r"agentId: (\w+)", text):
                        run["id"] = idents[-1]           # in the foreground it follows the report
                        launched[run["id"]] = b["tool_use_id"]
                    if not text.startswith("Async agent launched"):
                        run["done"] = True               # a foreground run returns its report

            if kind in ("queue-operation", "attachment", "user") \
                    and "<status>completed</status>" in line:
                for ident in re.findall(r"<tool-use-id>([^<]+)</tool-use-id>", line):
                    if ident in runs:
                        runs[ident]["done"] = True
    return runs


def record_run(payload: dict) -> None:
    """Remember what the branch looked like when an agent was started or sent back to work."""
    inp = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()
    ident = payload.get("tool_use_id")
    folder = state_dir(cwd, "runs")
    if not ident or not folder:
        return
    brief = f"{inp.get('description')} {inp.get('prompt')}"
    if payload.get("tool_name") == "SendMessage":
        to = str(inp.get("to") or "")
        first = next((r for i, r in agent_runs(payload.get("transcript_path") or "").items()
                      if not r["resumed"] and r.get("id") == to), None)
        if first is None:
            return                                       # another session, or an agent unknown here
        brief = f"{first['brief']} {inp.get('message')}"
    refs = git(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"], cwd) or ""
    names = {re.sub(r"^refs/(heads|remotes/origin)/", "", ref) for ref in refs.split("\n")}
    saw = {}
    for branch in names - {"", "HEAD", os.path.basename(BASE)}:
        if branch in brief and names_branch(brief, branch):
            tip = resolve(branch, cwd)
            lines = changed_lines(tip, cwd) if tip else None
            if lines is not None:
                saw[branch] = lines
    if not saw:
        return
    save(os.path.join(folder, safe_name(ident) + ".json"), saw)
    prune(folder)


def resolve(branch: str, cwd: str) -> str | None:
    """The branch here, or else as it was last fetched."""
    return next((t for t in (f"refs/heads/{branch}", f"refs/remotes/origin/{branch}")
                 if git(["rev-parse", "--verify", "-q", t + "^{commit}"], cwd)), None)


def block(message: str) -> int:
    print(f"Blocked by the agent guard (.claude/hooks/agent_guard.py).\n\n{message}", file=sys.stderr)
    return 2


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return 0
    if payload.get("tool_name") in ("Agent", "Task", "SendMessage"):
        try:
            record_run(payload)
        except Exception as exc:         # never stop an agent; the PR asks for the run again
            print(f"agent_guard.py could not record this run: {exc}", file=sys.stderr)
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    cmd = (payload.get("tool_input") or {}).get("command") or ""
    if "gh" not in cmd or not re.search(r"\bpr\b", cmd):
        return 0                                        # the hook runs on every Bash call
    try:
        create = find_pr_command(cmd, payload.get("cwd") or os.getcwd())
    except Exception as exc:
        # Only exit 2 blocks, so a crash here would wave the PR through.
        if not re.search(r"\bpr\s+(create|new)\b", cmd):
            return 0
        return block(f"It could not parse this command ({type(exc).__name__}: {exc}).\n"
                     f"Run `gh pr create` as a plain command of its own.")
    if create is None or skip_reason(create["env"]):
        return 0

    cwd = create["cwd"]
    if cwd is None:
        return block("It cannot follow the `cd` before `gh pr create`, so it cannot tell which branch\n"
                     "the PR is for. Use a literal path to a directory that already exists.")
    root = git(["rev-parse", "--show-toplevel"], cwd)
    if not root:
        return 0
    loaded = load_rules(root)
    if loaded is None:
        return block("`.claude/hooks/agent-map.json` is unreadable, so it cannot tell which checks this PR\n"
                     "needs. Fix that file first.")
    rules, recheck = loaded
    if not rules:
        return 0

    head = option(create["args"], "--head", "-H")
    if head and "$" in head:
        return block(f"It cannot tell which branch `--head {head}` means. Write the branch name literally.")
    branch = (head or git(["rev-parse", "--abbrev-ref", "HEAD"], cwd) or "").split(":")[-1]
    tip = resolve(branch, cwd) if head else "HEAD"
    diff = git(["-c", "core.quotePath=false", "diff", "--name-only", f"{BASE}...{tip}"], cwd) if tip else None
    now = changed_lines(tip, cwd) if diff is not None else None
    if now is None:
        diff = None
    if diff is None:
        return block(f"It cannot compare `{branch}` with `{BASE}`, so it cannot tell which checks this PR\n"
                     f"needs. Run `git fetch origin` and try again.")

    wanted = due(rules, [f for f in diff.splitlines() if f])
    folder = state_dir(cwd, "runs") or ""
    records: dict[str, list[dict]] = {}
    for ident, run in agent_runs(payload.get("transcript_path") or "").items():
        if run["done"] and names_branch(run["brief"], branch):
            records.setdefault(run["agent"], []).append(
                load(os.path.join(folder, safe_name(ident) + ".json")).get(branch))

    missing: list[tuple[dict, str]] = []
    for rule in wanted:
        seen = records.get(rule["agent"])
        if seen is None:
            missing.append((rule, f"no finished run names `{branch}` in its brief"))
        elif not any(s is not None for s in seen):
            missing.append((rule, "it ran, but there is no record of the code it saw"))
        else:
            count = unseen(rule, now, [s for s in seen if s is not None], recheck + 1)
            if count > recheck:
                missing.append((rule, f"{count} changed lines came after its last run"))
    required = [m for m in missing if m[0].get("required", True)]
    if not required:
        return 0

    def show(rows: list[tuple[dict, str]]) -> str:
        return "\n".join(f"  - `{r['agent']}`: {r.get('why', '')}\n      {because}" for r, because in rows)

    advised = [m for m in missing if not m[0].get("required", True)]
    also = f"\nAlso worth running for these files:\n{show(advised)}\n" if advised else ""
    return block(
        f"`{branch}` still needs:\n{show(required)}\n{also}\n"
        f"Run them now, in this order, with the Agent tool. Do not ask the user to name or\n"
        f"approve them; say in one plain sentence what is being checked and about how long it\n"
        f"takes. Commit first: only commits are recorded. Each brief must name the branch\n"
        f"`{branch}`, or the run does not count; add the range `{BASE}...{branch}` and the\n"
        f"issue number. An agent that already ran can be sent back with SendMessage to look at\n"
        f"what is new. Wait for each report, fix what it marks must-fix, commit, then re-issue\n"
        f"this command.\n\n"
        f"Only for a dependency bump, a change already reviewed elsewhere, or a user who said no:\n"
        f"put SKIP_AGENTS=\"<reason>\" directly before `gh` and tell the user it was skipped.")


if __name__ == "__main__":
    sys.exit(main())
