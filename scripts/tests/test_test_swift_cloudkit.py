"""Fixture tests for the zen_store_cloudkit Swift test runner. Run by `task test:scripts`.

The runner exists so that a regression in the Flutter-free Swift targets cannot leave CI green. So these
assert the ways it could pass without having run them: a test target it cannot run, a test directory the
manifest never declares, a `swift test` that exits 0 having run nothing, and a host it skips on without
saying so. `swift` is replaced by a stub script, so none of this needs Xcode; the real package is read
(never run) to pin that its three targets are found and none is Flutter-bound.

Written to the 3.9 floor, stdlib only (`unittest`, not pytest).
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
REAL_PACKAGE = SCRIPTS.parent / "client/zen_store_cloudkit/darwin/zen_store_cloudkit"

_spec = importlib.util.spec_from_file_location("test_swift_cloudkit", SCRIPTS / "test-swift-cloudkit.py")
ts = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = ts
_spec.loader.exec_module(ts)

HEADER = '// swift-tools-version: 5.9\nimport PackageDescription\nlet package = Package(\n    name: "p",\n    platforms: [.macOS("14.0")],\n'


def manifest(*targets: str) -> str:
    return HEADER + "    targets: [\n" + ",\n".join(targets) + "\n    ]\n)\n"


def make_package(root: Path, manifest_text: str, dirs: "list[str]") -> Path:
    root.mkdir(parents=True, exist_ok=True)
    (root / "Package.swift").write_text(manifest_text)
    for d in dirs:
        (root / d).mkdir(parents=True, exist_ok=True)
        (root / d / "X.swift").write_text("")
    return root


def run_quiet(*args) -> "tuple[int, str]":
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = ts.run(*args)
    return code, out.getvalue()


def good_output(**counts: int) -> str:
    return "".join(
        f"Test Case '-[{n}.{n}Class testCase{i}]' started.\nTest Case '-[{n}.{n}Class testCase{i}]' passed (0.001 seconds).\n"
        for n, c in counts.items()
        for i in range(c)
    )


class Parsing(unittest.TestCase):
    def test_real_package_has_three_runnable_test_targets_and_no_flutter(self):
        tools, platforms, targets = ts.parse_manifest((REAL_PACKAGE / "Package.swift").read_text())
        copy, tests = ts.plan(REAL_PACKAGE, targets)
        self.assertEqual(["ZenCloudKitAccessTests", "ZenDeliveryLedgerTests", "ZenRecordNamesTests"], tests)
        self.assertEqual(
            {"ZenCloudKitAccess", "ZenDeliveryLedger", "ZenRecordNames"} | set(tests), {t.name for t in copy}
        )
        self.assertNotIn("zen_store_cloudkit", {t.name for t in copy})
        self.assertIn("macOS", platforms)

    def test_a_commented_out_target_is_not_read(self):
        text = manifest('        .testTarget(name: "ATests", dependencies: ["A"])', '        .target(name: "A")')
        text = text.replace('.target(name: "A")', '.target(name: "A")\n        // .testTarget(name: "GhostTests")')
        _, _, targets = ts.parse_manifest(text)
        self.assertEqual({"ATests", "A"}, {t.name for t in targets})


class Planning(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def plan(self, text, dirs):
        pkg = make_package(self.root / "pkg", text, dirs)
        _, _, targets = ts.parse_manifest(text)
        return ts.plan(pkg, targets)

    def test_a_new_flutter_free_test_target_is_picked_up(self):
        text = manifest(
            '        .target(name: "A")',
            '        .testTarget(name: "ATests", dependencies: ["A"])',
            '        .target(name: "B")',
            '        .testTarget(name: "BTests", dependencies: ["B"])',
        )
        _, tests = self.plan(text, ["Sources/A", "Tests/ATests", "Sources/B", "Tests/BTests"])
        self.assertEqual(["ATests", "BTests"], tests)

    def test_a_test_target_that_needs_flutter_fails(self):
        text = manifest(
            '        .target(name: "A")',
            '        .target(name: "F", dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")])',
            '        .testTarget(name: "ATests", dependencies: ["A"])',
            '        .testTarget(name: "FTests", dependencies: ["F"])',
        )
        with self.assertRaises(ts.ScratchError) as cm:
            self.plan(text, ["Sources/A", "Sources/F", "Tests/ATests", "Tests/FTests"])
        self.assertIn("FTests", str(cm.exception))

    def test_settings_a_scratch_manifest_would_drop_fail(self):
        for extra in (
            'swiftSettings: [.define("X")]',
            'resources: [.process("r.json")]',
            'exclude: ["a.swift"]',
            'linkerSettings: [.linkedFramework("Security")]',
            'path: "elsewhere"',
        ):
            with self.subTest(extra=extra):
                text = manifest(
                    '        .target(name: "A", %s)' % extra,
                    '        .testTarget(name: "ATests", dependencies: ["A"])',
                )
                with self.assertRaises(ts.ScratchError) as cm:
                    self.plan(text, ["Sources/A", "Tests/ATests"])
                self.assertIn(extra.split(":")[0], str(cm.exception))

    def test_a_dependency_other_than_a_target_name_fails(self):
        text = manifest(
            '        .target(name: "A", dependencies: [.product(name: "Other", package: "Other")])',
            '        .testTarget(name: "ATests", dependencies: ["A"])',
        )
        with self.assertRaises(ts.ScratchError) as cm:
            self.plan(text, ["Sources/A", "Tests/ATests"])
        self.assertIn("Other", str(cm.exception))

    def test_settings_on_a_target_no_test_reaches_are_not_a_problem(self):
        text = manifest(
            '        .target(name: "A")',
            '        .testTarget(name: "ATests", dependencies: ["A"])',
            '        .target(name: "Plugin", dependencies: ["A"], resources: [.process("p.xcprivacy")])',
        )
        _, tests = self.plan(text, ["Sources/A", "Tests/ATests"])
        self.assertEqual(["ATests"], tests)

    def test_a_target_referenced_inside_a_dependencies_list_is_not_declared_twice(self):
        text = manifest(
            '        .target(name: "A")',
            '        .target(name: "B", dependencies: [.target(name: "A")])',
            '        .testTarget(name: "BTests", dependencies: ["B"])',
        )
        copy, tests = self.plan(text, ["Sources/A", "Sources/B", "Tests/BTests"])
        self.assertEqual(["BTests"], tests)
        self.assertEqual({"A", "B", "BTests"}, {t.name for t in copy})

    def test_targets_named_under_products_are_not_read_as_the_targets_array(self):
        text = HEADER.replace("    targets", "") + '    products: [.library(name: "l", targets: ["A"])],\n    targets: [\n        .target(name: "A"),\n        .testTarget(name: "ATests", dependencies: ["A"])\n    ]\n)\n'
        _, tests = self.plan(text, ["Sources/A", "Tests/ATests"])
        self.assertEqual(["ATests"], tests)

    def test_flutter_reached_through_another_target_still_fails(self):
        text = manifest(
            '        .target(name: "F", dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")])',
            '        .target(name: "Mid", dependencies: ["F"])',
            '        .testTarget(name: "MidTests", dependencies: ["Mid"])',
        )
        with self.assertRaises(ts.ScratchError):
            self.plan(text, ["Sources/F", "Sources/Mid", "Tests/MidTests"])

    def test_a_tests_directory_the_manifest_never_declares_fails(self):
        text = manifest('        .target(name: "A")', '        .testTarget(name: "ATests", dependencies: ["A"])')
        with self.assertRaises(ts.ScratchError) as cm:
            self.plan(text, ["Sources/A", "Tests/ATests", "Tests/OrphanTests"])
        self.assertIn("OrphanTests", str(cm.exception))

    def test_a_missing_sources_directory_fails(self):
        text = manifest('        .target(name: "A")', '        .testTarget(name: "ATests", dependencies: ["A"])')
        with self.assertRaises(ts.ScratchError):
            self.plan(text, ["Tests/ATests"])

    def test_no_test_targets_fails(self):
        with self.assertRaises(ts.ScratchError):
            self.plan(manifest('        .target(name: "A")'), ["Sources/A"])


FIXTURES = Path(__file__).resolve().parent / "fixtures"
THREE = ["ZenCloudKitAccessTests", "ZenDeliveryLedgerTests", "ZenRecordNamesTests"]
COUNTS = {"ZenCloudKitAccessTests": 32, "ZenDeliveryLedgerTests": 4, "ZenRecordNamesTests": 4}


class Output(unittest.TestCase):
    def test_a_swift_test_transcript_with_a_bundle_per_target_is_read(self):
        # `swift test` from this package on a Mac (Swift 6.4.2): one `<Target>.xctest` bundle each.
        seen, problems = ts.check_output((FIXTURES / "swift-test-output.txt").read_text(), THREE)
        self.assertEqual(COUNTS, seen)
        self.assertEqual([], problems)

    def test_the_transcript_from_githubs_macos_runner_is_read(self):
        # The same step on macos-latest (run 47480050637): ONE bundle, `zen_store_cloudkit_scratchPackageTests.xctest`,
        # holding all three targets. A parser keyed to per-target bundles read it as "ran nothing" and failed a green run.
        seen, problems = ts.check_output((FIXTURES / "swift-test-output-ci.txt").read_text(), THREE)
        self.assertEqual(COUNTS, seen)
        self.assertEqual([], problems)

    def test_a_real_transcript_missing_a_target_is_a_problem(self):
        for name in ("swift-test-output.txt", "swift-test-output-ci.txt"):
            with self.subTest(name):
                _, problems = ts.check_output((FIXTURES / name).read_text(), THREE + ["NewTests"])
                self.assertEqual(1, len(problems))
                self.assertIn("NewTests", problems[0])

    def test_every_target_passing_is_clean(self):
        seen, problems = ts.check_output(good_output(AT=4, BT=32), ["AT", "BT"])
        self.assertEqual({"AT": 4, "BT": 32}, seen)
        self.assertEqual([], problems)

    def test_a_target_with_no_result_is_a_problem(self):
        _, problems = ts.check_output(good_output(AT=4), ["AT", "BT"])
        self.assertEqual(1, len(problems))
        self.assertIn("BT", problems[0])

    def test_a_target_that_ran_zero_tests_is_a_problem(self):
        _, problems = ts.check_output(good_output(AT=0), ["AT"])
        self.assertTrue(problems)

    def test_a_failed_case_is_a_problem(self):
        out = good_output(AT=2) + "Test Case '-[AT.AClass testBad]' failed (0.002 seconds).\n"
        _, problems = ts.check_output(out, ["AT"])
        self.assertEqual(["AT: a test case failed"], problems)


class Run(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        text = manifest('        .target(name: "A")', '        .testTarget(name: "ATests", dependencies: ["A"])')
        self.pkg = make_package(self.root / "pkg", text, ["Sources/A", "Tests/ATests"])

    def stub(self, body: str) -> str:
        path = self.root / "swift"
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(path.stat().st_mode | stat.S_IEXEC)
        return str(path)

    def test_another_host_says_skipped_and_exits_zero(self):
        code, out = run_quiet(self.pkg, "linux", None)
        self.assertEqual(0, code)
        self.assertIn("SKIPPED", out)

    def test_a_mac_without_swift_fails(self):
        code, _ = run_quiet(self.pkg, "darwin", None)
        self.assertEqual(1, code)

    def test_swift_exiting_nonzero_fails(self):
        code, _ = run_quiet(self.pkg, "darwin", self.stub("exit 3\n"))
        self.assertEqual(3, code)

    def test_swift_exiting_zero_having_run_nothing_fails(self):
        code, _ = run_quiet(self.pkg, "darwin", self.stub("echo 'Build complete!'\n"))
        self.assertEqual(1, code)

    def test_swift_showing_every_target_passing_succeeds_and_the_scratch_is_removed(self):
        before = set(os.listdir(tempfile.gettempdir()))
        body = "cat <<'EOF'\n" + good_output(ATests=2) + "EOF\n"
        code, out = run_quiet(self.pkg, "darwin", self.stub(body))
        self.assertEqual(0, code)
        self.assertIn("ATests 2", out)
        leftovers = [n for n in set(os.listdir(tempfile.gettempdir())) - before if "zen-cloudkit-swift" in n]
        self.assertEqual([], leftovers)

    def test_the_scratch_holds_only_what_the_manifest_declares_and_the_package_is_untouched(self):
        marker = self.root / "seen-manifest"
        body = 'cp "$3/Package.swift" "%s"\ncat <<\'EOF\'\n%sEOF\n' % (marker, good_output(ATests=1))
        before = sorted(p.relative_to(self.pkg).as_posix() for p in self.pkg.rglob("*"))
        code, _ = run_quiet(self.pkg, "darwin", self.stub(body))
        self.assertEqual(0, code)
        text = marker.read_text()
        self.assertIn('.testTarget(name: "ATests", dependencies: ["A"])', text)
        self.assertIn('platforms: [.macOS("14.0")]', text)
        self.assertEqual(before, sorted(p.relative_to(self.pkg).as_posix() for p in self.pkg.rglob("*")))

    def test_a_scratch_that_cannot_be_removed_fails_instead_of_passing(self):
        from unittest import mock

        body = "cat <<'EOF'\n" + good_output(ATests=2) + "EOF\n"
        before = set(os.listdir(tempfile.gettempdir()))
        with mock.patch.object(ts.shutil, "rmtree", side_effect=OSError("busy")):
            code, out = run_quiet(self.pkg, "darwin", self.stub(body))
        self.assertEqual(1, code)
        self.assertIn("could not remove", out)
        # The mock left this run's scratch behind; remove only what this run created, since another run
        # of the task on this machine may be using its own at the same moment.
        import shutil

        for name in set(os.listdir(tempfile.gettempdir())) - before:
            if "zen-cloudkit-swift" in name:
                path = Path(tempfile.gettempdir()) / name
                if path.is_dir():
                    shutil.rmtree(path)
                else:
                    path.unlink(missing_ok=True)

    def test_sigterm_removes_the_scratch_and_stops_swift(self):
        import signal
        import subprocess
        import time

        swift_dir = self.root / "bin"
        swift_dir.mkdir()
        stub = swift_dir / "swift"
        stub.write_text("#!/bin/sh\necho started\nexec sleep 60\n")
        stub.chmod(stub.stat().st_mode | stat.S_IEXEC)
        before = set(os.listdir(tempfile.gettempdir()))
        env = dict(os.environ, PATH=str(swift_dir) + os.pathsep + os.environ["PATH"])
        proc = subprocess.Popen(
            [sys.executable, str(SCRIPTS / "test-swift-cloudkit.py"), "--package", str(self.pkg), "--host", "darwin"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env,
        )
        self.assertIn("started", "".join(proc.stdout.readline() for _ in range(2)))
        proc.send_signal(signal.SIGTERM)
        proc.communicate(timeout=20)
        self.assertEqual(128 + signal.SIGTERM, proc.returncode)
        leftovers = [n for n in set(os.listdir(tempfile.gettempdir())) - before if "zen-cloudkit-swift" in n]
        self.assertEqual([], leftovers)


if __name__ == "__main__":
    unittest.main()
