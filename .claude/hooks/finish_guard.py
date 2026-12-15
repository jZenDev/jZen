#!/usr/bin/env python3
"""Bring a session back to its pull request once that has merged.

A PR is usually merged long after the turn that opened it: GitHub does it when
the checks pass, or the user does. Nothing tells the session, so `main` stays
behind and the branch and worktree stay on disk until somebody remembers them.
The steps themselves are in the `finish-pr` skill; this hook only says when.

  PostToolUse Bash   after `gh pr create` and `gh pr merge`: remember the PR
  UserPromptSubmit   if a remembered PR has merged, say so, once
  Stop               if a merged PR still has a branch or worktree here, or main
                     lacks the merge, hold the turn, once, and name them

It only reads: from GitHub with `gh pr view`, and from git. It deletes nothing,
and a branch with commits that the PR did not have is named as one to keep. An
error in here never stops the work.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agent_guard import find_pr_command, git, load, prune, safe_name, save, state_dir, text_of  # noqa: E402

PR_URL = re.compile(r"https://github\.com/([\w.-]+/[\w.-]+)/pull/\d+")
# Options of `gh pr merge` that take a value, so that the value is not read as the PR.
MERGE_VALUES = {"-b", "--body", "-F", "--body-file", "-t", "--subject", "-A", "--author-email",
                "--match-head-commit", "-R", "--repo"}
FIELDS = "number,url,state,baseRefName,headRefName,headRefOid,mergeCommit,isCrossRepository"
MOST_PULLS = 5                  # each one is a call to GitHub


def view(args: list[str], cwd: str) -> dict | None:
    try:
        p = subprocess.run(["gh", "pr", "view", *args, "--json", FIELDS],
                           cwd=cwd, capture_output=True, text=True, errors="replace", timeout=5)
        pull = json.loads(p.stdout) if p.returncode == 0 else None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return pull if isinstance(pull, dict) and pull.get("url") else None


def merge_target(args: list[str]) -> list[str]:
    """The arguments of `gh pr merge` that say which PR: a number, URL or branch, and the repository."""
    target, repo, i = [], [], 0
    while i < len(args):
        if args[i] in MERGE_VALUES:
            if args[i] in ("-R", "--repo"):
                repo = ["-R", *args[i + 1:i + 2]]
            i += 1
        elif args[i].startswith("--repo="):
            repo = ["-R", args[i][7:]]
        elif not args[i].startswith("-") and not re.match(r"\d?[<>]", args[i]) and not target:
            target = [args[i]]
        i += 1
    return target + repo


def remembered(folder: str) -> list[dict]:
    """This session's PRs that are not finished, newest first."""
    try:
        names = os.listdir(folder)
    except OSError:
        return []
    pulls = [load(os.path.join(folder, n)) for n in names if n.endswith(".json")]
    pulls = [p for p in pulls if p.get("url") and not p.get("finished")]
    return sorted(pulls, key=lambda p: int(p["url"].rsplit("/", 1)[1]), reverse=True)[:MOST_PULLS]


def ours(url: str, cwd: str) -> bool:
    """Whether the PR belongs to this repository: another one's branches and main are not here."""
    hit = PR_URL.match(url)
    origin = git(["remote", "get-url", "origin"], cwd) or ""
    return bool(hit and re.search(r"[/:]" + re.escape(hit.group(1)) + r"(\.git)?/?$", origin, re.I))


def remember(folder: str, pull: dict) -> None:
    save(os.path.join(folder, safe_name(pull["url"]) + ".json"), pull)


def refresh(pull: dict, cwd: str) -> dict:
    """The PR with what GitHub says now. A merge is final, so it is asked about only once."""
    if pull.get("state") != "MERGED":
        pull = {**pull, **(view([pull["url"]], cwd) or {})}
        pull["finished"] = pull.get("state") == "CLOSED"
    return pull


def leftovers(pull: dict, cwd: str) -> list[str]:
    """What is still here of a merged PR, each as a plain statement."""
    found = []
    branch, head = pull.get("headRefName") or "", pull.get("headRefOid") or ""
    commit = (pull.get("mergeCommit") or {}).get("oid") or ""
    if commit and pull.get("baseRefName") == "main" and git(["merge-base", "--is-ancestor", commit, "refs/heads/main"], cwd) is None:
        found.append(f"local `main` does not have the merge commit {commit[:9]} yet")
    ref = f"refs/heads/{branch}"
    tip = git(["rev-parse", "--verify", "-q", ref], cwd)
    if not tip or branch in ("main", "master") or pull.get("isCrossRepository"):
        return found                     # a fork's branch may share its name with one of ours
    if tip != head and git(["merge-base", "--is-ancestor", tip, head], cwd) is None:
        return found + [f"KEEP the branch `{branch}`: it has commits that cannot be shown to be in the PR"]
    path = ""
    here = os.path.realpath(git(["rev-parse", "--show-toplevel"], cwd) or cwd)
    for line in (git(["worktree", "list", "--porcelain"], cwd) or "").split("\n"):
        if line.startswith("worktree "):
            path = line[len("worktree "):]
        elif line == f"branch {ref}":
            inside = " (this session runs in it: leave it first)" if os.path.realpath(path) == here else ""
            found.append(f"`{branch}` is checked out in {path}{inside}")
    return found + [f"the local branch `{branch}`"]


def after_command(payload: dict, cwd: str, folder: str) -> None:
    cmd = (payload.get("tool_input") or {}).get("command") or ""
    if "gh" not in cmd or not re.search(r"\bpr\b", cmd):
        return
    if found := find_pr_command(cmd, cwd):
        answer = payload.get("tool_response")
        text = answer.get("stdout") or "" if isinstance(answer, dict) else text_of(answer)
        urls = [m.group(0) for m in PR_URL.finditer(text)]
        if urls and ours(urls[-1], cwd):                 # its own address is the last thing it prints
            remember(folder, {"url": urls[-1]})
            prune(os.path.dirname(folder))
    if found := find_pr_command(cmd, cwd, ("merge",)):
        pull = view(merge_target(found["args"]), found["cwd"] or cwd)
        if pull and ours(pull["url"], cwd):
            before = load(os.path.join(folder, safe_name(pull["url"]) + ".json"))
            remember(folder, {**before, **pull})


def after_prompt(cwd: str, folder: str) -> None:
    news = []
    for pull in remembered(folder):
        pull = refresh(pull, cwd)
        if pull.get("state") == "MERGED" and not pull.get("told"):
            pull["told"] = True
            news.append(pull["url"])
        remember(folder, pull)
    if news:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": (
            f"Merged since this session last looked: {', '.join(news)}. Answer the user's message first. Then load "
            f"the `finish-pr` skill and do what is left from its step 2 on, unless the user said otherwise. "
            f"Archive sessions only if the user asked for it.")}}))


def at_stop(cwd: str, folder: str) -> int:
    held = []
    for pull in remembered(folder):
        if pull.get("state") != "MERGED":
            continue                     # not known to be merged; the next message asks GitHub again
        left = leftovers(pull, cwd)
        pull["finished"] = True          # held once at most: what stays after that was decided
        remember(folder, pull)
        if left:
            held.append(f"{pull['url']} is merged, and this is still here:\n" + "\n".join(f"  - {x}" for x in left))
    if not held:
        return 0
    print("Reminder from .claude/hooks/finish_guard.py.\n\n" + "\n\n".join(held) + "\n\n"
          "Follow steps 2 and 3 of the `finish-pr` skill, including its checks before anything is deleted.\n"
          "If something has to stay, or the user wants it to, leave it and say so. This is asked only once.",
          file=sys.stderr)
    return 2


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        cwd = payload.get("cwd") or os.getcwd()
        folder = state_dir(cwd, "pulls", safe_name(payload.get("session_id") or "none"))
        if not folder:
            return 0
        event = payload.get("hook_event_name")
        if event == "PostToolUse" and payload.get("tool_name") == "Bash":
            after_command(payload, cwd, folder)
        elif event == "UserPromptSubmit":
            after_prompt(cwd, folder)
        elif event == "Stop" and not payload.get("stop_hook_active"):
            return at_stop(cwd, folder)
    except Exception as exc:
        print(f"finish_guard.py: {type(exc).__name__}: {exc}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
