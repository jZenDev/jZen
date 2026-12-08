"""Every pnpm tree pins its pnpm, and no task goes around the pin. Run by `task test:scripts`.

Corepack runs the version in the "packageManager" field of the directory it is started in. Where
there is none, it downloads the newest pnpm on the registry, which the Corepack bundled with the
pinned Node may be unable to start: `audit:admin` then dies before auditing anything. A developer
with a cached pnpm never sees it, so only an empty runner does.

Written to the 3.9 floor, stdlib only (`unittest`, not pytest).
"""

from __future__ import annotations

import json
import re
import subprocess
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent.parent


def tracked(*patterns: str) -> list[Path]:
    out = subprocess.run(
        ["git", "ls-files", "--", *patterns],
        cwd=REPO, check=True, capture_output=True, text=True,
    ).stdout
    return [REPO / line for line in out.splitlines()]


class PnpmPins(unittest.TestCase):
    def test_every_pnpm_tree_pins_the_same_pnpm(self) -> None:
        locks = tracked("pnpm-lock.yaml", "*/pnpm-lock.yaml")
        self.assertTrue(locks, "found no pnpm-lock.yaml, so nothing was checked")
        pins = {
            str(lock.parent.relative_to(REPO)): json.loads(
                (lock.parent / "package.json").read_text(encoding="utf-8")
            ).get("packageManager")
            for lock in locks
        }
        self.assertEqual([], [tree for tree, pin in pins.items() if not pin], "unpinned trees")
        self.assertEqual(1, len(set(pins.values())), f"pins disagree: {pins}")

    def test_no_task_selects_a_tree_by_flag(self) -> None:
        """`pnpm --dir x` reads the pin of the current directory, not the one in `x`."""
        taskfiles = tracked("Taskfile*.yml", "*/Taskfile*.yml")
        self.assertTrue(taskfiles, "found no Taskfile, so nothing was checked")
        flag = re.compile(r"\bpnpm\s+(--dir|-C)\b")
        hits = [
            f"{path.relative_to(REPO)}:{number}"
            for path in taskfiles
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
            if flag.search(line) and not line.lstrip().startswith("#")
        ]
        self.assertEqual([], hits)


if __name__ == "__main__":
    unittest.main()
