#!/usr/bin/env python3
"""Fail if a macOS runner that uses zen_save_file lacks the entitlement it needs. Run by `task verify:save-file-entitlements`.

WHAT this enforces and WHY is `client/zen_save_file/README.md` "macOS setup" and the Taskfile's
`verify:save-file-entitlements` summary (`task verify:save-file-entitlements --summary`), which is
the operator-facing contract and stays there. This docstring covers only HOW.

**What is scanned.** The Dart packages git tracks under a given root (`git ls-files`, as `test:client`
finds its suites), so a scratch or ignored copy of an app is not judged. A runner is one that holds
`macos/Runner` or `macos/Runner.xcodeproj`; a plugin's `macos/` folder has neither.

**Who uses the package.** Each runner is resolved with `flutter pub get`, then the
`.dart_tool/package_graph.json` pub writes is walked from the runner along `dependencies` — the edges
pub itself resolved, so a package reached through three others counts, and nothing here has to read
YAML. `devDependencies` are left out: they are not in the shipped app. A pub workspace member's graph
is the workspace's, found above it; anything left in the member's own `.dart_tool` is ignored.
Resolving first is what keeps a graph written before a dependency was added from answering.

**Which files must grant it.** Every `*.entitlements` under `macos/Runner`, where `flutter create` puts
them. The Xcode project and `.xcconfig` files are deliberately not read: which file each build
configuration is signed with follows Xcode's precedence, includes, conditions and variables, and a
partial reading of those gives wrong verdicts. So a file kept outside `macos/Runner`, or a
configuration signed with none, is not seen, and the success line says so.

**No exemptions.** `file_picker` asks the running app for the entitlement before it saves, sandboxed
or not. An app can turn that check off (`FilePicker.skipEntitlementsChecks()`, meant for apps that are
not sandboxed); `zen_save_file` never calls it, and the key does no harm in such an app.

**Nothing passes vacuously.** A root that does not exist or holds no package, a resolution that fails,
git failing to list it, a graph or entitlements file that cannot be read and a runner that uses the
package with no entitlements file under `macos/Runner` are each a non-zero exit with the reason.

Written to the 3.9 floor, stdlib only.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lib  # noqa: E402  (sibling module; sys.path is set immediately above)

PACKAGE = "zen_save_file"
ENTITLEMENT = "com.apple.security.files.user-selected.read-write"
READ_ONLY = "com.apple.security.files.user-selected.read-only"

NAME = re.compile(r"^name:[ \t]*[\"']?([A-Za-z_]\w*)", re.MULTILINE)
WORKSPACE_MEMBER = re.compile(r"^resolution:[ \t]*[\"']?workspace\b", re.MULTILINE)


class ScanProblem(Exception):
    """Something that had to be read could not be, so no verdict about it exists."""


@dataclass(frozen=True)
class Hit:
    path: str
    problem: str
    chain: "tuple[str, ...]"

    def __str__(self) -> str:
        return f"{self.path}: {self.problem} (uses it: {' -> '.join(self.chain)})"


@dataclass
class Result:
    hits: "list[Hit]"
    errors: "list[str]"
    packages: int
    runners: int
    users: int


def _relative(path: Path) -> str:
    try:
        return Path(os.path.relpath(path)).as_posix()
    except ValueError:  # a different drive on Windows has no relative form
        return path.as_posix()


def _read(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as e:
        raise ScanProblem(f"{_relative(path)}: could not be read ({e.__class__.__name__}: {e})") from e


def find_packages(root: Path) -> "list[Path]":
    """The directory of every `pubspec.yaml` git tracks at or under `root`."""
    command = ["git", "-C", str(root), "ls-files", "-z", "--",
               ":(glob)pubspec.yaml", ":(glob)**/pubspec.yaml"]
    try:
        done = subprocess.run(command, capture_output=True)
    except OSError as e:
        raise ScanProblem(f"{_relative(root)}: `git ls-files` could not run ({e})") from e
    if done.returncode != 0:
        said = done.stderr.decode("utf-8", "replace").strip()
        raise ScanProblem(f"{_relative(root)}: `git ls-files` exited {done.returncode}: {said}")
    return [root / Path(os.fsdecode(name)).parent for name in done.stdout.split(b"\0") if name]


def is_runner(package: Path) -> bool:
    macos = package / "macos"
    return (macos / "Runner").is_dir() or (macos / "Runner.xcodeproj").is_dir()


# --- dependencies ----------------------------------------------------------------------------


def pub_get(flutter: str) -> "Callable[[Path], str | None]":
    """A resolver that runs `flutter pub get` in a package and returns why it failed, or None."""

    def resolve(package: Path) -> "str | None":
        executable = shutil.which(flutter)  # finds `flutter.bat` on Windows
        if executable is None:
            return f"'{flutter}' is not on PATH, so `flutter pub get` could not run"
        done = subprocess.run(
            [executable, "pub", "get"], cwd=package, capture_output=True, text=True, errors="replace"
        )
        if done.returncode != 0:
            said = (done.stderr or done.stdout).strip().splitlines()
            return f"`{flutter} pub get` exited {done.returncode}: " + " / ".join(said[-5:])
        return None

    return resolve


def _graph(package: Path, name: str, member: bool) -> "dict[str, list[str]]":
    """Every resolved package's dependencies, from the graph pub wrote for `package`."""
    resolved = package.resolve()
    for where in list(resolved.parents) if member else [resolved]:
        path = where / ".dart_tool" / "package_graph.json"
        if not path.is_file():
            continue
        try:
            data = json.loads(_read(path))
            if name not in data["roots"]:
                continue
            graph = {p["name"]: list(p["dependencies"]) for p in data["packages"]}
        except (ValueError, KeyError, TypeError) as e:
            raise ScanProblem(f"{_relative(path)}: could not be read as a package graph ({e!r})") from e
        if name in graph:
            return graph
    raise ScanProblem(
        f"{_relative(package)}: no .dart_tool/package_graph.json lists '{name}', so what it depends on "
        "is unknown (`flutter pub get` writes it)"
    )


def chain_to(graph: "dict[str, list[str]]", start: str, wanted: str) -> "tuple[str, ...] | None":
    """The shortest dependency path from `start` to `wanted`, or None."""
    queue = [(start,)]
    seen = {start}
    for path in queue:  # grows while it is walked: a breadth-first search
        if path[-1] == wanted:
            return path
        for dep in graph.get(path[-1], []):
            if dep not in seen:
                seen.add(dep)
                queue.append(path + (dep,))
    return None


# --- entitlements ----------------------------------------------------------------------------


def refusal(path: Path) -> "str | None":
    """Why this entitlements file does not grant the save, or None if it does."""
    try:
        with path.open("rb") as handle:
            values = plistlib.load(handle)
        if not isinstance(values, dict):
            raise ValueError("not a dictionary")
    except Exception as e:  # plistlib raises several unrelated types for a malformed file
        raise ScanProblem(f"{_relative(path)}: could not be read ({e.__class__.__name__}: {e})") from e
    if values.get(ENTITLEMENT) is True:
        return None
    if values.get(READ_ONLY) is True:
        return f"grants only {READ_ONLY} (read-only is not enough to save)"
    if ENTITLEMENT in values:
        return f"sets {ENTITLEMENT} to something other than <true/>"
    return f"does not grant {ENTITLEMENT}"


# --- the scan --------------------------------------------------------------------------------


def scan(paths: "list[str]", resolve: "Callable[[Path], str | None]") -> Result:
    result = Result([], [], 0, 0, 0)
    for raw in paths:
        root = Path(raw)
        if not root.is_dir():
            result.errors.append(f"{raw}: not a directory, so nothing under it could be scanned")
            continue
        try:
            packages = find_packages(root)
        except ScanProblem as e:
            result.errors.append(str(e))
            continue
        if not packages:
            result.errors.append(f"{raw}: no Dart package (a pubspec.yaml git tracks) found under it")
        result.packages += len(packages)
        for package in packages:
            if is_runner(package):
                result.runners += 1
                _check(package, resolve, result)
    return result


def _check(package: Path, resolve: "Callable[[Path], str | None]", result: Result) -> None:
    try:
        pubspec = _read(package / "pubspec.yaml")
        name = NAME.search(pubspec)
        if not name:
            raise ScanProblem(f"{_relative(package / 'pubspec.yaml')}: no package name found")
        failed = resolve(package)
        if failed:
            raise ScanProblem(f"{_relative(package)}: {failed}")
        graph = _graph(package, name.group(1), bool(WORKSPACE_MEMBER.search(pubspec)))
        chain = chain_to(graph, name.group(1), PACKAGE)
        if chain is None:
            return
        result.users += 1
        folder = package / "macos" / "Runner"
        files = sorted(folder.rglob("*.entitlements"))
        if not files:
            raise ScanProblem(
                f"{_relative(package)}: uses {PACKAGE}, and there is no *.entitlements file under "
                "macos/Runner to grant it"
            )
        for path in files:
            try:
                why = refusal(path)
            except ScanProblem as e:
                result.errors.append(str(e))
                continue
            if why:
                result.hits.append(Hit(_relative(path), why, chain))
    except ScanProblem as e:
        result.errors.append(str(e))


def main(argv: "list[str] | None" = None) -> int:
    ap = argparse.ArgumentParser(
        description=f"Fail if a macOS runner that uses {PACKAGE} lacks {ENTITLEMENT}."
    )
    ap.add_argument("paths", nargs="+", help="a Dart package, or a directory holding packages")
    ap.add_argument("--flutter", default="flutter", help="the Flutter command that resolves each runner")
    ap.add_argument(
        "--no-resolve", action="store_true",
        help="read the package graphs as they are (they may predate the pubspec)",
    )
    args = ap.parse_args(argv)

    print(f"Checking macOS entitlements for {PACKAGE}...")
    resolve = (lambda _p: None) if args.no_resolve else pub_get(args.flutter)
    result = scan(args.paths, resolve)
    failed = False

    if result.errors:
        lib.fail("the check could not be made, so it cannot vouch for these:", result.errors)
        failed = True
    if result.hits:
        lib.fail(f"a macOS runner uses {PACKAGE} without the entitlement:", [str(h) for h in result.hits])
        failed = True

    if not failed:
        found = f"{result.runners} macOS runner(s) in {result.packages} packages"
        if result.users:
            lib.ok(
                f"{found}; {result.users} use {PACKAGE}, and each *.entitlements file under macos/Runner "
                "grants read-write (the Xcode project is not read)"
            )
        else:
            lib.ok(f"{found}; none depends on {PACKAGE}")
        return 0
    if result.hits:
        print()
        print("macOS refuses every save without it. Add to EVERY entitlements file of the runner")
        print("(DebugProfile, Release and any other), next to what is there:")
        print(f"  <key>{ENTITLEMENT}</key>")
        print("  <true/>")
        print("See client/zen_save_file/README.md, \"macOS setup\".")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
