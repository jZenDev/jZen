#!/usr/bin/env python3
"""Fail if a macOS runner that uses zen_save_file lacks the entitlement it needs. Run by `task verify:save-file-entitlements`.

WHAT this enforces and WHY is `client/zen_save_file/README.md` "macOS setup" and the Taskfile's
`verify:save-file-entitlements` summary (`task verify:save-file-entitlements --summary`), which is
the operator-facing contract and stays there. This docstring covers only HOW.

**What is a runner.** A Dart package under a given root that holds `macos/Runner` or
`macos/Runner.xcodeproj`. A plugin's `macos/` folder has neither.

**Who uses the package.** Each runner is resolved with `flutter pub get`, then the
`.dart_tool/package_graph.json` pub writes is walked from the runner along `dependencies` — the edges
pub itself resolved, so a package reached through three others counts, and nothing here has to read
YAML. `devDependencies` are left out: they are not in the shipped app. A pub workspace member's graph
is the workspace's, found above it; anything left in the member's own `.dart_tool` is ignored.
Resolving first is what keeps a graph written before a dependency was added from answering.

**Which files must grant it.** Every `*.entitlements` under `macos/Runner`, plus every file a build
configuration of an *application* target names in `CODE_SIGN_ENTITLEMENTS` (its own, or the project's
when it sets none), plus any an `.xcconfig` under `macos/Runner` or `macos/Flutter` names. An app
extension signs with its own file and never runs the plugin, so its target is not read. The project
file is matched in the layout Xcode writes, one object per two-tab block.

**No exemptions.** The plugin reads the entitlement from the running app and refuses to save without
it, sandboxed or not, so a runner that reaches the package has no configuration in which the key is
safely absent.

**Nothing passes vacuously.** A root that does not exist or holds no package, a resolution that fails,
a graph or entitlements file that cannot be read, a project with no application target and a setting
holding a variable this script cannot expand are each a non-zero exit with the reason.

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

# Directories never descended into: hidden ones (`.dart_tool`, `.symlinks`, `.git`) are skipped by
# rule; these hold build output, other people's sources and Flutter's generated plugin links.
SKIP_DIRS = frozenset({"build", "node_modules", "ephemeral", "Pods"})

NAME = re.compile(r"^name:[ \t]*[\"']?([A-Za-z_]\w*)", re.MULTILINE)
WORKSPACE_MEMBER = re.compile(r"^resolution:[ \t]*[\"']?workspace\b", re.MULTILINE)

# One object of a project.pbxproj: `\t\tID /* comment */ = {` ... `\t\t};`.
PBX_OBJECT = re.compile(r"^\t\t(\w+)(?: /\*.*?\*/)? = \{\n(.*?)^\t\t\};", re.MULTILINE | re.DOTALL)
# `CODE_SIGN_ENTITLEMENTS = x;`, also in its conditional spelling `"..[sdk=macosx*]" = x;`.
PBX_SETTING = re.compile(
    r"^\s*\"?CODE_SIGN_ENTITLEMENTS(?:\[[^\]]*\])*\"?\s*=\s*(\"(?:[^\"\\]|\\.)*\"|[^;\n]*);",
    re.MULTILINE,
)
XCCONFIG_SETTING = re.compile(
    r"^[ \t]*CODE_SIGN_ENTITLEMENTS(?:\[[^\]]*\])*[ \t]*=[ \t]*(.*?)[ \t]*(?://.*)?$", re.MULTILINE
)
SOURCE_ROOT = re.compile(r"\$[({](?:SRCROOT|SOURCE_ROOT|PROJECT_DIR)[)}]")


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
    """Every directory at or under `root` that holds a `pubspec.yaml`."""
    found: "list[Path]" = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
        if "pubspec.yaml" in filenames:
            found.append(Path(dirpath))
    return found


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


# --- signing settings ------------------------------------------------------------------------


def _unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] == '"':
        value = value[1:-1]
    return value.strip()


def signing_settings(pbxproj: str) -> "list[tuple[str, str, list[str]]]":
    """(target, configuration, entitlements values) for each configuration of an application target.

    A configuration that sets none takes the project configuration of the same name; an empty list
    means neither sets one.
    """
    objects = dict(PBX_OBJECT.findall(pbxproj))

    def field(body: str, key: str) -> "str | None":
        m = re.search(rf"^\t\t\t{key} = (.*?);$", body, re.MULTILINE)
        return _unquote(re.sub(r"\s*/\*.*?\*/", "", m.group(1))) if m else None

    def configurations(owner: str) -> "dict[str, list[str]]":
        listed = objects.get(field(owner, "buildConfigurationList") or "", "")
        block = re.search(r"buildConfigurations = \((.*?)\);", listed, re.DOTALL)
        ids = re.findall(r"^\s*(\w+)", block.group(1), re.MULTILINE) if block else []
        found: "dict[str, list[str]]" = {}
        for ident in ids:
            body = objects.get(ident)
            if body is None:
                raise ScanProblem(f"build configuration {ident} is listed but not defined")
            # An empty value is kept: it overrides the project's setting with "no file".
            found[field(body, "name") or ident] = [_unquote(v) for v in PBX_SETTING.findall(body)]
        return found

    project: "dict[str, list[str]]" = {}
    targets: "list[str]" = []
    for body in objects.values():
        kind = field(body, "isa")
        if kind == "PBXProject":
            project = configurations(body)
        elif kind == "PBXNativeTarget" and field(body, "productType") == "com.apple.product-type.application":
            targets.append(body)

    settings: "list[tuple[str, str, list[str]]]" = []
    for body in targets:
        name = field(body, "name") or "?"
        own = configurations(body)
        if not own:
            raise ScanProblem(f"application target {name} has no build configuration this gate can read")
        for config, values in own.items():
            named = values or project.get(config, [])
            settings.append((name, config, [v for v in named if v]))
    if not settings:
        raise ScanProblem("no application target found, so which entitlements the app is signed with is unknown")
    return settings


def _expand(value: str, macos: Path) -> Path:
    expanded = SOURCE_ROOT.sub(lambda _m: macos.as_posix(), value)
    if "$" in expanded:
        raise ScanProblem(
            f"{_relative(macos)}: CODE_SIGN_ENTITLEMENTS is '{value}', which holds a variable this gate "
            "cannot expand, so that file was not read"
        )
    return Path(os.path.normpath(macos / expanded))


def entitlement_files(macos: Path) -> "tuple[list[Path], list[str], list[str]]":
    """(files that must grant it, configurations signed with none, errors) for one runner."""
    errors: "list[str]" = []
    unsigned: "list[str]" = []
    files = set((macos / "Runner").rglob("*.entitlements"))

    values: "list[str]" = []
    for folder in ("Runner", "Flutter"):
        for config in sorted((macos / folder).rglob("*.xcconfig")):
            if "ephemeral" in config.parts:
                continue
            try:
                values.extend(v for v in map(_unquote, XCCONFIG_SETTING.findall(_read(config))) if v)
            except ScanProblem as e:
                errors.append(str(e))
    from_xcconfig = bool(values)

    pbxproj = macos / "Runner.xcodeproj" / "project.pbxproj"
    try:
        for target, config, named in signing_settings(_read(pbxproj)):
            values.extend(named)
            if not named and not from_xcconfig:
                unsigned.append(f"configuration {config} of target {target}")
    except ScanProblem as e:
        message = str(e)
        errors.append(message if "project.pbxproj" in message else f"{_relative(pbxproj)}: {message}")

    for value in values:
        try:
            files.add(_expand(value, macos))
        except ScanProblem as e:
            errors.append(str(e))
    if not files and not errors:
        errors.append(f"{_relative(macos)}: no entitlements file found, so the gate has checked nothing here")
    return sorted(files), unsigned, sorted(set(errors))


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
        packages = find_packages(root)
        if not packages:
            result.errors.append(f"{raw}: no Dart package (a pubspec.yaml) found under it")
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
        files, unsigned, errors = entitlement_files(package.resolve() / "macos")
        result.errors.extend(errors)
        project = _relative(package / "macos/Runner.xcodeproj/project.pbxproj")
        result.hits.extend(Hit(project, f"{u} names no entitlements file", chain) for u in unsigned)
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
            lib.ok(f"{found}; {result.users} use {PACKAGE}, each entitlements file grants read-write")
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
