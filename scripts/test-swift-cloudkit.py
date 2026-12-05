#!/usr/bin/env python3
"""Run zen_store_cloudkit's Flutter-free Swift tests. Run by `task test:client:swift`.

WHAT it covers and WHY is the Taskfile's `test:client:swift` summary and
`client/zen_store_cloudkit/README.md`; this docstring covers only HOW.

**Why a scratch package.** `swift test` in the package directory cannot work: its manifest depends on
`../FlutterFramework`, which a Flutter build generates. The Flutter-free targets (`ZenRecordNames`,
`ZenDeliveryLedger`, `ZenCloudKitAccess`) need none of it, so this copies them and their tests into
a package of its own under a temporary directory, runs `swift test` there, and deletes it. No tracked
file is touched and nothing is hand-edited.

**Nothing is a list kept by hand.** The targets are read from `Package.swift`. A test target is
Flutter-free when neither it nor any target it depends on, however indirectly, names the
`FlutterFramework` product; every such target is run. So a new Flutter-free test target is picked up
by being declared, and a new test target that DOES need Flutter, which this cannot run, fails the
task rather than being skipped. The same goes for a directory under `Tests/` the manifest never
declares (SwiftPM would ignore it) and a target whose sources cannot be copied.

**Nothing passes vacuously.** After the run, the XCTest output must show at least one passing test case
for every test target and no failing one; a target that ran no tests, or is missing from the output,
fails. A non-macOS host announces a skip and exits 0 (the package imports CloudKit and Security, so
no other host can build it); a Mac without `swift` fails, because that is a broken toolchain, not
a different host.

Written to the 3.9 floor, stdlib only.
"""

from __future__ import annotations

import argparse
import re
import shutil
import signal
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lib  # noqa: E402  (sibling module; sys.path is set immediately above)

DEFAULT_PACKAGE = "client/zen_store_cloudkit/darwin/zen_store_cloudkit"
FLUTTER_PRODUCT = "FlutterFramework"


class ScratchError(Exception):
    """The package cannot be turned into a scratch package that runs everything it declares."""


@dataclass
class Target:
    name: str
    is_test: bool
    deps: List[str] = field(default_factory=list)  # names of targets in this package
    names_flutter: bool = False  # it lists the FlutterFramework product itself
    unsupported: List[str] = field(default_factory=list)  # what the scratch manifest would drop


def _close_of(src: str, open_at: int) -> int:
    """Index of the bracket closing the one at `open_at`, skipping string literals."""
    pairs = {"(": ")", "[": "]"}
    stack = []
    i = open_at
    n = len(src)
    while i < n:
        c = src[i]
        if c == '"':
            i += 1
            while i < n and src[i] != '"':
                i += 2 if src[i] == "\\" else 1
        elif c in pairs:
            stack.append(pairs[c])
        elif stack and c == stack[-1]:
            stack.pop()
            if not stack:
                return i
        i += 1
    raise ScratchError("Package.swift has an unbalanced bracket; cannot read its targets")


def _balanced(src: str, open_at: int) -> str:
    """The text inside the bracket at `open_at`."""
    return src[open_at + 1 : _close_of(src, open_at)]


def _top_level_args(body: str) -> "List[tuple[str, str]]":
    """`(label, value)` for each labelled argument of a call body, at its top level only."""
    args: List[tuple] = []
    depth = 0
    start = 0
    i = 0
    n = len(body)
    while i <= n:
        c = body[i] if i < n else ","
        if c == '"':
            i += 1
            while i < n and body[i] != '"':
                i += 2 if body[i] == "\\" else 1
        elif c in "([":
            depth += 1
        elif c in ")]":
            depth -= 1
        elif c == "," and depth == 0:
            m = re.match(r"\s*(\w+)\s*:(.*)", body[start:i], re.DOTALL)
            if m:
                args.append((m.group(1), m.group(2)))
            start = i + 1
        i += 1
    return args


def _top_level_targets(array: str) -> "List[tuple[str, str]]":
    """`(kind, body)` of each `.target(` / `.testTarget(` that is an element of the array itself.

    A `.target(name: "A")` written inside another target's `dependencies:` list is a reference to A,
    not a second declaration of it, so only calls at the array's own level count.
    """
    found = []
    call = re.compile(r"\.(target|testTarget)\(")
    i = 0
    while i < len(array):
        m = call.match(array, i)
        if m:
            close = _close_of(array, m.end() - 1)
            found.append((m.group(1), array[m.end() : close]))
            i = close
        i += 1
    return found


def _strip_comments(src: str) -> str:
    """`src` without `//` and `/* */` comments, so a commented-out target is not read as one."""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.DOTALL)
    out = []
    for line in src.splitlines():
        in_str = False
        cut = len(line)
        for i, c in enumerate(line):
            if c == '"':
                in_str = not in_str
            elif not in_str and line.startswith("//", i):
                cut = i
                break
        out.append(line[:cut])
    return "\n".join(out)


def parse_manifest(manifest: str) -> "tuple[str, str, List[Target]]":
    """`(tools_version_line, platforms_clause, targets)` read from a Package.swift."""
    tools = re.match(r"\s*(// swift-tools-version:[^\n]*)", manifest)
    if not tools:
        raise ScratchError("Package.swift has no `// swift-tools-version:` line")
    src = _strip_comments(manifest)

    platforms = ""
    m = re.search(r"\bplatforms:\s*\[", src)
    if m:
        platforms = "platforms: [" + _balanced(src, m.end() - 1) + "],"

    package = re.search(r"\bPackage\(", src)
    if not package:
        raise ScratchError("Package.swift has no `Package(` call")
    # `targets:` also appears under `.library(...)` in `products:`, so take the package's own argument.
    array = [v for k, v in _top_level_args(_balanced(src, package.end() - 1)) if k == "targets"]
    if not array:
        raise ScratchError("Package.swift has no `targets:` array")
    targets: List[Target] = []
    for kind, body in _top_level_targets(array[0]):
        name = re.search(r'\bname:\s*"([^"]+)"', body)
        if not name:
            raise ScratchError("a target in Package.swift has no literal name")
        deps_m = re.search(r"\bdependencies:\s*\[", body)
        deps_text = _balanced(body, deps_m.end() - 1) if deps_m else ""
        # Only `name` and `dependencies` reach the scratch manifest, so anything else a target sets
        # (compile settings, resources, excludes, a path) would run under different conditions from
        # the real build; a dependency that is not a bare target name or the Flutter product is
        # dropped just the same.
        unsupported = [k for k, _ in _top_level_args(body) if k not in ("name", "dependencies")]
        names_flutter = bool(re.search(r'\.product\(\s*name:\s*"%s"' % FLUTTER_PRODUCT, deps_text))
        rest = re.sub(r'\.product\(\s*name:\s*"%s"[^)]*\)' % FLUTTER_PRODUCT, "", deps_text)
        # `.target(name: "A")` and `.byName(name: "A")` are another spelling of the bare string "A".
        spelled = r'\.(?:target|byName)\(\s*name:\s*("[^"]+")\s*\)'
        rest = re.sub(spelled, r"\1", rest)
        unsupported += [f"dependency {d}" for d in re.findall(r"\.\w+\([^)]*\)", rest)]
        targets.append(
            Target(
                name=name.group(1),
                is_test=kind == "testTarget",
                deps=re.findall(r'"([^"]+)"', re.sub(r"\.\w+\([^)]*\)", "", rest)),
                names_flutter=names_flutter,
                unsupported=unsupported,
            )
        )
    if not targets:
        raise ScratchError("Package.swift declares no targets")
    return tools.group(1), platforms, targets


def plan(package: Path, targets: List[Target]) -> "tuple[List[Target], List[str]]":
    """`(what_to_copy, test_target_names)`; raises ScratchError for anything left unrunnable."""
    by_name: Dict[str, Target] = {}
    for t in targets:
        if t.name in by_name:
            raise ScratchError(f"target {t.name} is declared twice in Package.swift")
        by_name[t.name] = t

    def closure(name: str, seen: "Optional[Dict[str, Target]]" = None) -> Dict[str, Target]:
        seen = {} if seen is None else seen
        if name in seen:
            return seen
        if name not in by_name:
            raise ScratchError(f"{name} is depended on but not declared in Package.swift")
        seen[name] = by_name[name]
        for dep in by_name[name].deps:
            closure(dep, seen)
        return seen

    tests = sorted(t.name for t in targets if t.is_test)
    if not tests:
        raise ScratchError("Package.swift declares no test targets")

    # A directory under Tests/ the manifest never declares is built by nobody and run by nobody.
    tests_dir = package / "Tests"
    on_disk = sorted(p.name for p in tests_dir.iterdir() if p.is_dir()) if tests_dir.is_dir() else []
    undeclared = [d for d in on_disk if d not in tests]
    if undeclared:
        raise ScratchError(
            "Tests/ holds " + ", ".join(undeclared) + " with no `.testTarget` in Package.swift, "
            "so SwiftPM would never run it"
        )

    needed: Dict[str, Target] = {}
    flutter_bound = []
    for name in tests:
        reached = closure(name)
        if any(t.names_flutter for t in reached.values()):
            flutter_bound.append(name)
        needed.update(reached)
    if flutter_bound:
        raise ScratchError(
            ", ".join(flutter_bound) + " depends on " + FLUTTER_PRODUCT + ", which only a Flutter "
            "build provides, so this task cannot run it. Split the logic it tests into a "
            "target with no Flutter dependency (as ZenRecordNames is), or run it another way "
            "and say how in the package README; it is not skipped quietly."
        )
    for t in needed.values():
        if t.unsupported:
            raise ScratchError(
                f"target {t.name} sets " + ", ".join(t.unsupported) + ", which the scratch manifest "
                "does not carry over, so it would be tested under conditions the real build does not "
                "use. Teach scripts/test-swift-cloudkit.py to carry it, or keep it out of a "
                "Flutter-free target."
            )
        src = package / ("Tests" if t.is_test else "Sources") / t.name
        if not src.is_dir():
            raise ScratchError(f"target {t.name} has no directory at {src.relative_to(package)}")
    return list(needed.values()), tests


def write_scratch(package: Path, scratch: Path, tools: str, platforms: str, copy: List[Target]) -> None:
    """Lay out the scratch package: a manifest of only `copy`, and each target's directory."""
    lines = [tools, "", "import PackageDescription", "", "let package = Package(", '    name: "zen_store_cloudkit_scratch",']
    if platforms:
        lines.append("    " + platforms)
    lines.append("    targets: [")
    for t in sorted(copy, key=lambda t: (t.is_test, t.name)):
        deps = ", ".join(f'"{d}"' for d in t.deps)
        kind = "testTarget" if t.is_test else "target"
        lines.append(f'        .{kind}(name: "{t.name}", dependencies: [{deps}]),')
    lines += ["    ]", ")", ""]
    (scratch / "Package.swift").write_text("\n".join(lines))
    for t in copy:
        sub = "Tests" if t.is_test else "Sources"
        shutil.copytree(package / sub / t.name, scratch / sub / t.name)


# `Test Case '-[ZenRecordNamesTests.ZenRecordNamesTests testX]' passed (0.001 seconds).` The part before
# the dot is the module, which is the test target's name. The suite lines are NOT used: SwiftPM prints one
# `<Target>.xctest` bundle per target with some Xcodes and a single `<package>Tests.xctest` holding every
# target with others (GitHub's macos-latest does the second), while the case lines read the same in both.
CASE = re.compile(r"^Test Case '-\[(\w+)\.\w+ [^\]]+\]' (passed|failed)", re.MULTILINE)


def check_output(output: str, tests: List[str]) -> "tuple[Dict[str, int], List[str]]":
    """`(passed_cases_per_target, problems)`: each test target must have run, and passed, every case."""
    seen: Dict[str, int] = {}
    problems: List[str] = []
    for module, verdict in CASE.findall(output):
        if verdict == "passed":
            seen[module] = seen.get(module, 0) + 1
        else:
            problems.append(f"{module}: a test case failed")
    for name in tests:
        if seen.get(name, 0) == 0:
            problems.append(f"{name}: swift test showed no passing test case for it")
    return {n: seen.get(n, 0) for n in tests}, sorted(set(problems))


def remove_scratch(scratch: Path) -> List[str]:
    """Delete the scratch package and the lock files SwiftPM leaves beside it; return what remains."""
    left: List[str] = []
    try:
        shutil.rmtree(scratch)
    except OSError as e:
        left.append(f"{scratch}: {e}")
    # SwiftPM names two lock files in the temp directory after the scratch path.
    for stray in Path(tempfile.gettempdir()).glob(f"*{scratch.name}*"):
        if stray == scratch:
            continue
        try:
            stray.unlink(missing_ok=True)
        except OSError as e:
            left.append(f"{stray}: {e}")
    return left


def run(package: Path, host: str, swift: Optional[str]) -> int:
    if host != "darwin":
        lib.warn(
            f"SKIPPED: zen_store_cloudkit's Swift tests need macOS (the package imports CloudKit and "
            f"Security); this host is {host}. Nothing was run. CI's macos-runner job runs them."
        )
        return 0
    if swift is None:
        lib.fail("`swift` is not on PATH. Install Xcode or its Command Line Tools (`xcode-select --install`).")
        return 1
    manifest = package / "Package.swift"
    if not manifest.is_file():
        lib.fail(f"no Package.swift at {manifest}")
        return 1
    try:
        tools, platforms, targets = parse_manifest(manifest.read_text())
        copy, tests = plan(package, targets)
    except ScratchError as e:
        lib.fail(str(e))
        return 1

    scratch = Path(tempfile.mkdtemp(prefix="zen-cloudkit-swift-"))
    proc = None
    # A SIGTERM (a CI cancel, a closed terminal) would skip the `finally` below and leave the scratch
    # package behind, so it becomes an exit that runs it.
    previous = signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))
    try:
        write_scratch(package, scratch, tools, platforms, copy)
        lib.info("swift test: " + ", ".join(tests) + f" (scratch package {scratch})")
        sys.stdout.flush()  # a pipe is block-buffered; keep this line ahead of swift's own output
        proc = subprocess.Popen(
            [swift, "test", "--package-path", str(scratch)],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        captured = []
        assert proc.stdout is not None
        for line in proc.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()  # so a CI log follows the run instead of arriving at the end
            captured.append(line)
        code = proc.wait()
    finally:
        signal.signal(signal.SIGTERM, previous)
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            if proc.stdout is not None:
                proc.stdout.close()
        leftovers = remove_scratch(scratch)

    if leftovers:
        lib.fail("could not remove everything this run created", leftovers)
        return 1
    if code != 0:
        lib.fail(f"swift test exited {code}")
        return code
    seen, problems = check_output("".join(captured), tests)
    if problems:
        lib.fail("swift test exited 0 but did not show every test target passing", problems)
        return 1
    lib.ok(", ".join(f"{n} {seen[n]}" for n in tests) + f" ({sum(seen[n] for n in tests)} tests)")
    return 0


def main(argv: "Optional[List[str]]" = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--package", type=Path, default=lib.repo_root() / DEFAULT_PACKAGE)
    ap.add_argument("--host", default=sys.platform, help=argparse.SUPPRESS)  # for the fixture tests
    args = ap.parse_args(argv)
    return run(args.package, args.host, shutil.which("swift"))


if __name__ == "__main__":
    sys.exit(main())
