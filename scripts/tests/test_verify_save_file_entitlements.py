"""Fixture tests for the zen_save_file macOS entitlement gate. Run by `task test:scripts`.

A missing entitlement fails nothing else: the app builds, every suite passes, and the save throws when
a person presses the button. So this gate is the only thing standing there, and these tests assert both
halves of it: that a runner reaching zen_save_file without the entitlement is caught, however it
reaches it, and that "we did not look" (no package, unresolved dependencies, an unreadable
entitlements file) never exits like "clean".

The pub resolution is stubbed: each fixture writes the `.dart_tool/package_graph.json` that
`flutter pub get` would, and a stand-in `flutter` that only records or fails the call. Each fixture
is a git work tree, because the gate reads the packages git tracks. The runner is not only invented:
`RealRunner` copies zen_demo's own entitlements files.

Written to the 3.9 floor, stdlib only (`unittest`, not pytest).
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
REPO = SCRIPTS.parent
REAL_RUNNER = REPO / "apps/zen_demo/zen_demo_client/macos"

# Loaded by path because the script is executed, not imported (hence its hyphen). Registered in
# sys.modules because @dataclass resolves its own module from there.
_spec = importlib.util.spec_from_file_location(
    "verify_save_file_entitlements", SCRIPTS / "verify-save-file-entitlements.py"
)
ve = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = ve
_spec.loader.exec_module(ve)

READ_WRITE = "com.apple.security.files.user-selected.read-write"
READ_ONLY = "com.apple.security.files.user-selected.read-only"
SANDBOX = "com.apple.security.app-sandbox"

GOOD = {SANDBOX: True, READ_WRITE: True}

# An Xcode project whose application target signs Release with no entitlements file at all.
SIGNS_NOTHING = (
    "\t\tTT /* Runner */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = LL;\n"
    '\t\t\tname = Runner;\n\t\t\tproductType = "com.apple.product-type.application";\n\t\t};\n'
    "\t\tLL /* list */ = {\n\t\t\tisa = XCConfigurationList;\n"
    "\t\t\tbuildConfigurations = (\n\t\t\t\tRR,\n\t\t\t);\n\t\t};\n"
    "\t\tRR /* Release */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tname = Release;\n\t\t};\n"
)


def write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def entitlements(path: Path, values: dict) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(values))
    return path


class Fixture(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name).resolve()
        self.addCleanup(self._tmp.cleanup)
        self._cwd = os.getcwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, self._cwd)
        self.resolved: "list[Path]" = []
        self.git("init", "-q")

    def git(self, *args: str) -> None:
        subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True)

    def package(self, rel: str, name: str, workspace: bool = False) -> Path:
        extra = "resolution: workspace\n" if workspace else ""
        write(self.root / rel / "pubspec.yaml", f"name: {name}\n{extra}")
        return self.root / rel

    def graph(self, where: Path, roots: "list[str]", deps: "dict[str, list[str]]",
              dev: "dict[str, list[str]] | None" = None) -> None:
        packages = [
            {"name": n, "dependencies": d, "devDependencies": (dev or {}).get(n, [])}
            for n, d in deps.items()
        ]
        write(where / ".dart_tool/package_graph.json",
              json.dumps({"configVersion": 1, "roots": roots, "packages": packages}))

    def runner(self, rel: str = "client/app", name: str = "app", deps: "list[str] | None" = None,
               debug: "dict | None" = GOOD, release: "dict | None" = GOOD) -> Path:
        pkg = self.package(rel, name)
        direct = ["zen_save_file"] if deps is None else deps
        self.graph(pkg, [name], {name: direct, "zen_save_file": ["file_picker"], "file_picker": []})
        (pkg / "macos/Runner.xcodeproj").mkdir(parents=True, exist_ok=True)
        if debug is not None:
            entitlements(pkg / "macos/Runner/DebugProfile.entitlements", debug)
        if release is not None:
            entitlements(pkg / "macos/Runner/Release.entitlements", release)
        return pkg

    def scan(self, *paths: str, track: bool = True):
        if track:
            self.git("add", "-A")
        return ve.scan(list(paths) or ["client"], resolve=self._resolve)

    def _resolve(self, package: Path) -> "str | None":
        self.resolved.append(package.resolve())
        return None

    def main(self, *args: str) -> "tuple[int, str]":
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = ve.main(list(args))
        return code, out.getvalue()

    def assert_clean(self, result) -> None:
        self.assertEqual(([str(h) for h in result.hits], result.errors), ([], []))

    def hit_files(self, result) -> "list[str]":
        return sorted(Path(h.path).name for h in result.hits)


class TheDefect(Fixture):
    def test_a_runner_with_the_entitlement_everywhere_is_clean(self) -> None:
        self.runner()
        result = self.scan()
        self.assert_clean(result)
        self.assertEqual((result.runners, result.users), (1, 1))

    def test_read_only_is_not_enough(self) -> None:
        self.runner(debug={SANDBOX: True, READ_ONLY: True}, release={SANDBOX: True, READ_ONLY: True})
        result = self.scan()
        self.assertEqual(self.hit_files(result), ["DebugProfile.entitlements", "Release.entitlements"])
        self.assertIn("read-only", str(result.hits[0]))

    def test_one_file_without_it_fails_though_the_others_have_it(self) -> None:
        self.runner(release={SANDBOX: True})
        self.assertEqual(self.hit_files(self.scan()), ["Release.entitlements"])

    def test_only_a_true_boolean_grants_it(self) -> None:
        for value in (False, "true", 1):
            with self.subTest(value=value):
                self.runner(release={READ_WRITE: value})
                self.assertEqual(self.hit_files(self.scan()), ["Release.entitlements"])

    def test_a_commented_out_key_does_not_count(self) -> None:
        pkg = self.runner()
        write(pkg / "macos/Runner/Release.entitlements",
              '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>\n'
              f"<!-- <key>{READ_WRITE}</key><true/> -->\n</dict></plist>\n")
        self.assertEqual(self.hit_files(self.scan()), ["Release.entitlements"])

    def test_a_non_sandboxed_runner_needs_it_too(self) -> None:
        # The plugin reads the entitlement whether or not the app is sandboxed.
        self.runner(release={SANDBOX: False})
        self.assertEqual(self.hit_files(self.scan()), ["Release.entitlements"])

    def test_every_file_under_runner_counts_whatever_its_name(self) -> None:
        pkg = self.runner()
        entitlements(pkg / "macos/Runner/Profile.entitlements", {SANDBOX: True})
        entitlements(pkg / "macos/Runner/Flavors/Store.entitlements", {SANDBOX: True})
        self.assertEqual(self.hit_files(self.scan()), ["Profile.entitlements", "Store.entitlements"])

    def test_main_exits_non_zero_and_says_what_to_add(self) -> None:
        self.runner(release={SANDBOX: True})
        self.git("add", "-A")
        code, out = self.main("--no-resolve", "client")
        self.assertEqual(code, 1)
        self.assertIn("client/app/macos/Runner/Release.entitlements", out)
        self.assertIn(f"<key>{READ_WRITE}</key>", out)


class TheXcodeProjectIsNotRead(Fixture):
    """The verdict is about the files under macos/Runner, and says so."""

    def test_a_pass_says_what_was_not_looked_at(self) -> None:
        # Release signed with nothing at all: only Debug names a file, in an .xcconfig.
        pkg = self.runner(release=None)
        write(pkg / "macos/Runner.xcodeproj/project.pbxproj", SIGNS_NOTHING)
        write(pkg / "macos/Runner/Configs/Debug.xcconfig",
              "CODE_SIGN_ENTITLEMENTS = Runner/DebugProfile.entitlements\n")
        self.git("add", "-A")
        code, out = self.main("--no-resolve", "client")
        self.assertEqual(code, 0, out)
        self.assertIn("under macos/Runner", out)
        self.assertIn("the Xcode project is not read", out)

    def test_signing_settings_neither_pass_nor_fail_a_runner(self) -> None:
        settings = {
            "a second application target": (
                "macos/Runner.xcodeproj/project.pbxproj",
                '\t\tAA /* Helper */ = {\n\t\t\tisa = PBXNativeTarget;\n'
                '\t\t\tproductType = "com.apple.product-type.application";\n\t\t};\n'),
            "a variable in the path": (
                "macos/Runner.xcodeproj/project.pbxproj",
                'CODE_SIGN_ENTITLEMENTS = "$(TARGET_NAME)/x.entitlements";\n'),
            "an xcconfig elsewhere": (
                "macos/Config/Release.xcconfig",
                "CODE_SIGN_ENTITLEMENTS = Runner/Release.entitlements\n"),
        }
        for name, (rel, text) in settings.items():
            with self.subTest(name):
                pkg = self.runner()
                write(pkg / rel, text)
                self.assert_clean(self.scan())
                (pkg / rel).unlink()

    def test_an_app_extension_beside_runner_keeps_its_own_file(self) -> None:
        pkg = self.runner()
        entitlements(pkg / "macos/Share/Share.entitlements", {SANDBOX: True})
        self.assert_clean(self.scan())


class WhoUsesThePackage(Fixture):
    def test_a_runner_that_does_not_reach_the_package_needs_nothing(self) -> None:
        self.runner(deps=[], debug={SANDBOX: True}, release={SANDBOX: True})
        result = self.scan()
        self.assert_clean(result)
        self.assertEqual((result.runners, result.users), (1, 0))

    def test_a_transitive_dependency_counts(self) -> None:
        pkg = self.runner(release={SANDBOX: True})
        self.graph(pkg, ["app"], {"app": ["backup"], "backup": ["exporter"],
                                  "exporter": ["zen_save_file"], "zen_save_file": []})
        result = self.scan()
        self.assertEqual(self.hit_files(result), ["Release.entitlements"])
        self.assertIn("app -> backup -> exporter -> zen_save_file", str(result.hits[0]))

    def test_a_dev_dependency_is_not_shipped(self) -> None:
        pkg = self.runner(release={SANDBOX: True})
        self.graph(pkg, ["app"], {"app": [], "zen_save_file": []}, dev={"app": ["zen_save_file"]})
        self.assert_clean(self.scan())

    def test_a_dependency_cycle_ends(self) -> None:
        pkg = self.runner()
        self.graph(pkg, ["app"], {"app": ["a"], "a": ["b"], "b": ["a"]})
        self.assert_clean(self.scan())

    def test_a_workspace_member_reads_the_workspace_graph(self) -> None:
        pkg = self.package("client/app", "app", workspace=True)
        write(self.root / "client/pubspec.yaml", "name: ws\nworkspace:\n  - app\n")
        self.graph(self.root / "client", ["ws", "app"], {"app": ["zen_save_file"], "ws": []})
        entitlements(pkg / "macos/Runner/DebugProfile.entitlements", {SANDBOX: True})
        entitlements(pkg / "macos/Runner/Release.entitlements", {SANDBOX: True})
        # A graph left from before the package joined the workspace must not be believed.
        self.graph(pkg, ["app"], {"app": []})
        self.assertEqual(len(self.scan().hits), 2)

    def test_the_workspace_graph_may_sit_above_the_scanned_root(self) -> None:
        pkg = self.package("client/app", "app", workspace=True)
        self.graph(self.root / "client", ["app"], {"app": ["zen_save_file"]})
        entitlements(pkg / "macos/Runner/Release.entitlements", {SANDBOX: True})
        self.assertEqual(len(self.scan("client/app").hits), 1)

    def test_every_runner_is_resolved_before_its_graph_is_read(self) -> None:
        one = self.runner("client/one", "one")
        two = self.runner("client/two", "two")
        self.package("client/lib_only", "lib_only")
        self.scan()
        self.assertEqual(self.resolved, [one, two])

    def test_a_package_git_does_not_track_is_left_alone(self) -> None:
        # As in test:client: a scratch or ignored runner is not part of the application.
        one = self.runner("client/one", "one")
        write(self.root / ".gitignore", "client/ignored/\n")
        self.runner("client/ignored", "ignored", release={SANDBOX: True})
        self.git("add", "-A")
        self.runner("client/untracked", "untracked", release={SANDBOX: True})
        result = self.scan(track=False)
        self.assert_clean(result)
        self.assertEqual((self.resolved, result.packages), ([one], 1))

    def test_a_root_that_is_itself_the_package(self) -> None:
        self.runner(release={SANDBOX: True})
        self.assertEqual(len(self.scan("client/app").hits), 1)

    def test_a_plugin_with_a_macos_folder_is_not_a_runner(self) -> None:
        pkg = self.package("client/plugin", "plugin")
        write(pkg / "macos/Classes/Plugin.swift", "")
        result = self.scan()
        self.assert_clean(result)
        self.assertEqual((result.runners, result.packages), (0, 1))


class NothingPassesVacuously(Fixture):
    def assert_error(self, result, text: str) -> None:
        self.assertTrue(any(text in e for e in result.errors), result.errors)

    def test_a_root_that_does_not_exist(self) -> None:
        self.assert_error(self.scan("nowhere"), "not a directory")

    def test_a_root_with_no_package(self) -> None:
        (self.root / "client").mkdir()
        self.assert_error(self.scan(), "no Dart package")

    def test_a_root_outside_a_git_work_tree(self) -> None:
        self.runner()
        shutil.rmtree(self.root / ".git")
        self.assert_error(self.scan(track=False), "git ls-files")

    def test_a_failed_resolution(self) -> None:
        self.runner()
        self.git("add", "-A")
        result = ve.scan(["client"], resolve=lambda _p: "pub get exited 66")
        self.assert_error(result, "pub get exited 66")

    def test_an_unresolved_runner(self) -> None:
        pkg = self.runner()
        shutil.rmtree(pkg / ".dart_tool")
        self.assert_error(self.scan(), "package_graph.json")

    def test_a_graph_that_does_not_list_the_runner(self) -> None:
        pkg = self.runner()
        self.graph(pkg, ["someone_else"], {"someone_else": []})
        self.assert_error(self.scan(), "package_graph.json")

    def test_a_graph_that_is_not_json(self) -> None:
        pkg = self.runner()
        write(pkg / ".dart_tool/package_graph.json", "{")
        self.assert_error(self.scan(), "could not be read")

    def test_a_pubspec_with_no_name(self) -> None:
        pkg = self.runner()
        write(pkg / "pubspec.yaml", "version: 1.0.0\n")
        self.assert_error(self.scan(), "no package name")

    def test_a_user_with_no_entitlements_file_under_runner(self) -> None:
        pkg = self.runner(debug=None, release=None)
        (pkg / "macos/Runner").mkdir()
        entitlements(pkg / "macos/Signing/Release.entitlements", GOOD)
        self.assert_error(self.scan(), "no *.entitlements file under")

    def test_a_file_that_is_not_a_plist(self) -> None:
        pkg = self.runner()
        write(pkg / "macos/Runner/Release.entitlements", "not a plist")
        self.assert_error(self.scan(), "could not be read")

    def test_a_flutter_command_that_is_not_there(self) -> None:
        self.runner()
        self.git("add", "-A")
        code, out = self.main("--flutter", "no-such-flutter", "client")
        self.assertEqual(code, 1)
        self.assertIn("no-such-flutter", out)

    def test_a_flutter_command_that_fails(self) -> None:
        self.runner()
        self.git("add", "-A")
        # Python run with the arguments `pub get` exits non-zero: there is no script named `pub`.
        code, out = self.main("--flutter", sys.executable, "client")
        self.assertEqual(code, 1)
        self.assertIn("pub get", out)


@unittest.skipUnless(REAL_RUNNER.is_dir(), "needs the jZen checkout's own runner")
class RealRunner(Fixture):
    """zen_demo's macOS entitlements, copied, as an application that adds zen_save_file has them."""

    def copy(self) -> Path:
        pkg = self.package("client/app", "app")
        self.graph(pkg, ["app"], {"app": ["zen_save_file"], "zen_save_file": []})
        for rel in ("Runner/DebugProfile.entitlements", "Runner/Profile.entitlements",
                    "Runner/Release.entitlements"):
            (pkg / "macos" / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REAL_RUNNER / rel, pkg / "macos" / rel)
        return pkg

    def test_it_fails_as_shipped_and_passes_once_each_file_has_the_key(self) -> None:
        pkg = self.copy()
        result = self.scan()
        self.assertEqual(result.errors, [])
        self.assertEqual(
            self.hit_files(result),
            ["DebugProfile.entitlements", "Profile.entitlements", "Release.entitlements"],
        )
        for f in (pkg / "macos/Runner").glob("*.entitlements"):
            f.write_text(f.read_text().replace("<dict>", f"<dict>\n<key>{READ_WRITE}</key>\n<true/>"))
        self.assert_clean(self.scan())


class Wiring(unittest.TestCase):
    """The gate protects an application only if a task it already runs calls it."""

    def task_body(self, taskfile: str, name: str) -> str:
        lines = (REPO / taskfile).read_text(encoding="utf-8").split("\n")
        start = lines.index(f"  {name}:")
        end = next((i for i in range(start + 1, len(lines))
                    if lines[i].startswith("  ") and lines[i][2:3].isalpha()), len(lines))
        return "\n".join(lines[start:end])

    def test_an_application_inherits_it_through_test_client(self) -> None:
        self.assertIn("- task: verify:save-file-entitlements",
                      self.task_body("Taskfile.app.yml", "test:client"))
        self.assertIn("verify-save-file-entitlements.py",
                      self.task_body("Taskfile.app.yml", "verify:save-file-entitlements"))

    def test_jzen_runs_it_in_task_test_and_in_ci(self) -> None:
        self.assertIn("- task: verify:save-file-entitlements", self.task_body("Taskfile.yml", "test"))
        self.assertIn("task verify:save-file-entitlements",
                      (REPO / ".github/workflows/ci.yml").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
