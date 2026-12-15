#!/usr/bin/env python3
"""Summon the project's subagents at the moment they are due.

A subagent nobody remembers is a subagent nobody runs: `visual-verify` sat in
.claude/agents/ for months and no jZen session ever called it. Neither the user
nor the model should have to know these names, so the trigger is the one command
every change passes through.

This is a PreToolUse hook on `gh pr create`. It works out which files the branch
changes, reads .claude/hooks/agent-map.json for the agents those files call for,
and looks in the session transcript for a finished run of each. If one is
missing it blocks, and the reason it hands back tells Claude to run the agent
now, without asking the user to name or approve it.

What counts as a run:

  * it finished -- a background agent that was only launched does not count;
  * it belongs to this branch -- its brief names it. A review of some other
    branch or PR, in the same session, says nothing about this one.

A rule with `"required": false` never blocks by itself. It is mentioned when
something else does.

Escape hatch, for a dependency bump, a change already reviewed elsewhere, or a
user who said no: SKIP_AGENTS="<reason>" directly before `gh`. The reason must be
words, so that the skip can be read later.
"""

from __future__ import annotations

import fnmatch
import json
import os
import re
import subprocess
import sys

BASE = "origin/main"
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
ASSIGNMENT = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.S)
VARIABLE = re.compile(r"\$(?:\{(\w+)\}|(\w+))")
# Words that may stand before the command they run.
PREFIXES = {"env", "sudo", "nohup", "time", "command", "exec", "if", "then", "else", "do", "!", "{"}
MIN_REASON = 8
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


def find_create(cmd: str, cwd: str) -> dict | None:
    """The first `gh pr create` the command runs: its arguments, environment and directory.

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
        if positional[:1] == ["pr"] and positional[1:] in (["create"], ["new"]):
            args = [expand(a) for a in rest[j:]]
            if "--help" not in args and "-h" not in args:
                return {"args": args, "env": env, "cwd": where}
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
        p = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def matches(rel: str, patterns: list[str]) -> bool:
    base = os.path.basename(rel)
    return any(fnmatch.fnmatch(rel, p) or fnmatch.fnmatch(base, p) for p in patterns)


def load_rules(root: str) -> list[dict] | None:
    """The rules, [] when the project has no map, None when the map is broken."""
    path = os.path.join(root, ".claude", "hooks", "agent-map.json")
    try:
        with open(path, encoding="utf-8") as fh:
            rules = json.load(fh)["rules"]
    except FileNotFoundError:
        return []
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if not isinstance(rules, list):
        return None
    return [r for r in rules if isinstance(r, dict) and r.get("agent")]


def due(rules: list[dict], files: list[str]) -> list[dict]:
    return [r for r in rules
            if any(matches(f, r.get("paths") or ["*"]) and not matches(f, r.get("exempt") or [])
                   for f in files)]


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


def finished_runs(transcript: str, branch: str) -> set[str]:
    """Agents with a finished run whose brief names this branch."""
    runs: dict[str, str] = {}       # tool_use id -> agent
    done: set[str] = set()
    try:
        fh = open(transcript, encoding="utf-8", errors="replace")
    except OSError:
        return set()
    with fh:
        for line in fh:
            # Transcripts reach tens of megabytes; parse only lines that can matter.
            if not ('"Agent"' in line or '"Task"' in line or "tool-use-id" in line
                    or (runs and '"tool_result"' in line)):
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
                if kind == "assistant" and b.get("type") == "tool_use" \
                        and b.get("name") in ("Agent", "Task"):
                    inp = b.get("input") or {}
                    if names_branch(f"{inp.get('description')} {inp.get('prompt')}", branch):
                        runs[b.get("id")] = inp.get("subagent_type")
                elif kind == "user" and b.get("type") == "tool_result" \
                        and b.get("tool_use_id") in runs and not b.get("is_error") \
                        and not text_of(b.get("content")).startswith("Async agent launched"):
                    done.add(b["tool_use_id"])           # a foreground run returns its report

            if kind in ("queue-operation", "attachment", "user") \
                    and "<status>completed</status>" in line:
                done.update(i for i in re.findall(r"<tool-use-id>([^<]+)</tool-use-id>", line)
                            if i in runs)
    return {runs[i] for i in done}


def block(message: str) -> int:
    print(f"Blocked by the agent guard (.claude/hooks/agent_guard.py).\n\n{message}", file=sys.stderr)
    return 2


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    cmd = (payload.get("tool_input") or {}).get("command") or ""
    if "gh" not in cmd or not re.search(r"\bpr\b", cmd):
        return 0                                        # the hook runs on every Bash call
    try:
        create = find_create(cmd, payload.get("cwd") or os.getcwd())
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
    rules = load_rules(root)
    if rules is None:
        return block("`.claude/hooks/agent-map.json` is unreadable, so it cannot tell which checks this PR\n"
                     "needs. Fix that file first.")
    if not rules:
        return 0

    head = option(create["args"], "--head", "-H")
    if head and "$" in head:
        return block(f"It cannot tell which branch `--head {head}` means. Write the branch name literally.")
    branch = (head or git(["rev-parse", "--abbrev-ref", "HEAD"], cwd) or "").split(":")[-1]
    tips = [branch, f"origin/{branch}"] if head else ["HEAD"]
    tip = next((t for t in tips if git(["rev-parse", "--verify", "-q", t + "^{commit}"], cwd)), None)
    diff = git(["diff", "--name-only", f"{BASE}...{tip}"], cwd) if tip else None
    if diff is None:
        return block(f"It cannot compare `{branch}` with `{BASE}`, so it cannot tell which checks this PR\n"
                     f"needs. Run `git fetch origin` and try again.")

    wanted = due(rules, [f for f in diff.splitlines() if f])
    ran = finished_runs(payload.get("transcript_path") or "", branch)
    missing = [r for r in wanted if r["agent"] not in ran]
    required = [r for r in missing if r.get("required", True)]
    if not required:
        return 0

    def show(rs: list[dict]) -> str:
        return "\n".join(f"  - `{r['agent']}`: {r.get('why', '')}" for r in rs)

    advised = [r for r in missing if not r.get("required", True)]
    also = f"\nAlso worth running for these files:\n{show(advised)}\n" if advised else ""
    return block(
        f"No finished run names `{branch}` in its brief for:\n{show(required)}\n{also}\n"
        f"Run them now, in this order, with the Agent tool. Do not ask the user to name or\n"
        f"approve them; say in one plain sentence what is being checked and about how long it\n"
        f"takes. Each brief must name the branch `{branch}`, or the run does not count; add the\n"
        f"range `{BASE}...{branch}` and the issue number. Wait for each report, fix what it marks\n"
        f"must-fix, commit, then re-issue this command.\n\n"
        f"Only for a dependency bump, a change already reviewed elsewhere, or a user who said no:\n"
        f"put SKIP_AGENTS=\"<reason>\" directly before `gh` and tell the user it was skipped.")


if __name__ == "__main__":
    sys.exit(main())
