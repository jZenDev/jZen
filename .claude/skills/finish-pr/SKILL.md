---
name: finish-pr
description: Merge a PR once its checks are green, bring main up to date, then clean up and archive what the work left behind. Use whenever the user asks, in any words or language, to merge, pull, clean up or archive after a PR ("merge when green, pull and clean up", "мерджи, стягивай и чисти", "смерджено"), and before running `gh pr merge`. Encodes what may be deleted after a squash merge, what belongs to somebody else, and when an issue may be closed.
---

# Finishing a PR

The request covers the steps the user named, for the PR this session worked on. "Merge" alone does
not ask for archiving, and neither an approval nor green checks ask for a merge. If it is unclear which PR is
meant, ask.

## 1. Merge

1. Everything is pushed: `git status --short` shows nothing of yours, and the PR's `headRefOid`
   equals your `HEAD`.
2. The PR text is true for that head. Correct it before the merge, not after.
3. Checks still running: turn on auto-merge (squash). Checks green: merge with
   `gh pr merge <n> --squash`. Never use `--admin` or skip a failing check. If a permission check
   refuses the merge, hand it to the user instead of trying another way in.
4. A red check is read before it is rerun. A refused download or a missing runner is worth one
   rerun of the failed jobs; a failing test is not.

Do not poll for the merge. End the turn and say what is left. At the start of the next turn, whatever it
is about, look at the PR and finish the steps below if it has merged.

## 2. Confirm, then pull

```sh
gh pr view <n> --json state,headRefOid,mergeCommit,closingIssuesReferences
git fetch --prune origin
git fetch origin pull/<n>/head
```

Go on only when `state` is `MERGED`. `CLOSED` is not merged: keep everything and say so.

Then bring `main` up to date. The checkout is shared, so look first
(`git status --short`, `git branch --show-current`):

| The checkout | Do |
|---|---|
| on `main` | `git pull --ff-only` |
| on your merged branch, no changes that are not yours | `git switch main && git pull --ff-only` |
| on your merged branch, with changes that are not yours | leave it there, run `git fetch origin main:main`, tell the user |
| on any other branch | leave it there, run `git fetch origin main:main` |

If git refuses because a file would be overwritten, stop and report it. No stash, no reset. Check
that the PR's `mergeCommit` is now in `main`.

## 3. Clean up what this work created

Delete only what this session, or a subagent or session it started, created. Not being sure who
made something is a reason to leave it and name it.

- **Worktrees first**, since git will not delete a branch that is checked out in one. Use
  `git worktree remove <dir>` without `--force`: if it refuses, look at what is in there.
- **The local branch.** After a squash merge `git branch -d` may refuse, because the commits
  themselves are not in `main`. Do not go straight to `-D`. Prove that the merged PR had all of them:

  ```sh
  git merge-base --is-ancestor <branch> <headRefOid> && git branch -D <branch>
  ```

  If that fails, the branch holds commits that were never merged. Keep it and report them.
- **The remote branch.** GitHub deletes it on merge here, so it is normally gone after
  `--prune`. If it is still there, check for an open PR stacked on it (`gh pr list --base <branch>`)
  before deleting it.
- **Processes and containers** that you started, by the PID or the name you started them with.
  Never by pattern: other projects run on this machine.
- **Temporary files**, by their full literal path.

Other people's branches, old worktrees and stashes are not part of this. Mention them once if
there are many; do not remove them.

## 4. The issue

Read it (`gh issue view <n> --comments`). Tick a box only when a merged change or a run you can
name proves it. A test on a desktop does not prove "on a real device". Close the issue only when
every box is ticked. If the merge closed it with boxes still open, tell the user and offer to
reopen it.

## 5. Archive

Only when the user asked for it. Find the sessions this one started (`list_sessions` with
`linked: true`) and archive those that are finished: idle, nothing uncommitted, their PR merged or
closed, or no PR at all because the result was only a report. Name each one you archived or kept, with the reason.

Archiving this session ends the conversation. Do it only if the user meant this session too, as
the very last step and after the report.

## Report

Say what was merged and at which commit, where `main` is now, what was deleted, and what was left
and why. Never say "everything is cleaned up" when something was left.
