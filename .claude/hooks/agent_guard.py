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
  * it belongs to this branch -- it started after the previous PR this session
    opened, or its brief names the branch. A session that opens several PRs
    therefore owes a run for each.

A rule with `"required": false` never blocks by itself. It is mentioned when
something else does.

Escape hatch, for a dependency bump, a change already reviewed elsewhere, or a
user who said no: prefix the command with SKIP_AGENTS="<reason>". The reason
must be words, so that the skip can be read later.
"""

from __future__ import annotations

import fnmatch
import json
import os
import re
import shlex
import subprocess
import sys

BASE = "origin/main"
PR_CREATE = re.compile(r"\bgh\s+pr\s+create\b")
PR_URL = re.compile(r"/pull/\d+")
SKIP = re.compile(r"""\bSKIP_AGENTS=(?:"([^"]*)"|'([^']*)'|(\S*))""")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
MIN_REASON = 8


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


def creates_pr(cmd: str) -> bool:
    text = strip_heredocs(cmd)
    text = re.sub(r"'[^']*'", " ", text)
    text = re.sub(r'"[^"]*"', " ", text)
    return bool(PR_CREATE.search(text)) and not re.search(r"\s--help\b", text)


def skip_reason(cmd: str) -> str | None:
    """The stated reason, or None when there is no skip or it says nothing."""
    m = SKIP.search(strip_heredocs(cmd))
    if not m:
        return None
    reason = next((g for g in m.groups() if g is not None), "").strip()
    return reason if len(reason) >= MIN_REASON else None


def working_dir(cmd: str, cwd: str) -> str:
    """Where `gh` will run: the last `cd` before it, else the session's cwd."""
    text = strip_heredocs(cmd)
    m = PR_CREATE.search(text)
    for c in re.finditer(r"""\bcd\s+("[^"]+"|'[^']+'|[^\s;&|]+)""", text[:m.start()] if m else ""):
        path = os.path.join(cwd, os.path.expanduser(c.group(1).strip("\"'")))
        if os.path.isdir(path):
            cwd = path
    return cwd


def option(cmd: str, *names: str) -> str | None:
    text = strip_heredocs(cmd)
    m = PR_CREATE.search(text)
    try:
        toks = shlex.split(text[m.end():]) if m else []
    except ValueError:
        return None
    for i, tok in enumerate(toks):
        if tok in names and i + 1 < len(toks):
            return toks[i + 1]
        for n in names:
            if n.startswith("--") and tok.startswith(n + "="):
                return tok[len(n) + 1:]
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


def load_rules(root: str) -> list[dict]:
    path = os.path.join(root, ".claude", "hooks", "agent-map.json")
    try:
        with open(path, encoding="utf-8") as fh:
            rules = json.load(fh)["rules"]
    except FileNotFoundError:
        return []
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f"agent-map.json is unreadable ({exc}); no agent will be summoned.", file=sys.stderr)
        return []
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


def finished_runs(transcript: str, branch: str) -> set[str]:
    """Agents with a finished run that belongs to this branch."""
    runs: dict[str, dict] = {}      # tool_use id -> {agent, brief, done}
    creating: set[str] = set()      # ids of Bash calls that create a PR
    try:
        fh = open(transcript, encoding="utf-8", errors="replace")
    except OSError:
        return set()
    with fh:
        for line in fh:
            # Transcripts reach tens of megabytes; parse only lines that can matter.
            if not ('"Agent"' in line or "tool-use-id" in line or "pr create" in line
                    or '"tool_result"' in line):
                continue
            try:
                e = json.loads(line)
            except ValueError:
                continue
            kind = e.get("type")
            message = e.get("message")
            content = message.get("content") if isinstance(message, dict) else None

            if kind == "assistant" and isinstance(content, list):
                for b in content:
                    if not isinstance(b, dict) or b.get("type") != "tool_use":
                        continue
                    inp = b.get("input") or {}
                    if b.get("name") in ("Agent", "Task"):
                        runs.setdefault(b.get("id"), {
                            "agent": inp.get("subagent_type"), "done": False,
                            "brief": f"{inp.get('description')} {inp.get('prompt')}"})
                    elif b.get("name") == "Bash" and creates_pr(inp.get("command") or ""):
                        creating.add(b.get("id"))
                continue

            if kind == "user" and isinstance(content, list):
                for b in content:
                    if not isinstance(b, dict) or b.get("type") != "tool_result":
                        continue
                    ident, body = b.get("tool_use_id"), text_of(b.get("content"))
                    if ident in creating and not b.get("is_error") and PR_URL.search(body):
                        # A PR went out. Earlier runs served it, unless the brief names this branch.
                        runs = {i: r for i, r in runs.items() if branch and branch in r["brief"]}
                    if ident in runs and not b.get("is_error") \
                            and not body.startswith("Async agent launched"):
                        runs[ident]["done"] = True       # a foreground run returns its report

            if kind in ("queue-operation", "attachment", "user") and "tool-use-id" in line \
                    and "<status>completed</status>" in line:
                for ident in re.findall(r"<tool-use-id>([^<]+)</tool-use-id>", line):
                    if ident in runs:
                        runs[ident]["done"] = True
    return {r["agent"] for r in runs.values() if r["done"]}


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    cmd = (payload.get("tool_input") or {}).get("command") or ""
    if not creates_pr(cmd) or skip_reason(cmd):
        return 0

    cwd = working_dir(cmd, payload.get("cwd") or os.getcwd())
    root = git(["rev-parse", "--show-toplevel"], cwd)
    if not root:
        return 0
    rules = load_rules(root)
    if not rules:
        return 0

    head = option(cmd, "--head", "-H")
    branch = (head or git(["rev-parse", "--abbrev-ref", "HEAD"], cwd) or "").split(":")[-1]
    tip = branch if head and git(["rev-parse", "--verify", "-q", branch], cwd) else "HEAD"
    diff = git(["diff", "--name-only", f"{BASE}...{tip}"], cwd)
    if diff is None:
        print(f"Blocked by the agent guard (.claude/hooks/agent_guard.py): cannot compare "
              f"`{tip}` with `{BASE}`, so it cannot tell which checks this PR needs. "
              f"Run `git fetch origin` and try again.", file=sys.stderr)
        return 2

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
    print(
        f"Blocked by the agent guard (.claude/hooks/agent_guard.py).\n\n"
        f"`{branch}` has no finished run of:\n{show(required)}\n{also}\n"
        f"Run them now, in this order, with the Agent tool. Do not ask the user to name or\n"
        f"approve them; say in one plain sentence what is being checked and about how long it\n"
        f"takes. Put the branch name `{branch}`, the range `{BASE}...{branch}` and the issue\n"
        f"number in each brief. Wait for each report, fix what it marks must-fix, commit, then\n"
        f"re-issue this command.\n\n"
        f"Only for a dependency bump, a change already reviewed elsewhere, or a user who said no:\n"
        f"prefix the command with SKIP_AGENTS=\"<reason>\" and tell the user it was skipped.",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
