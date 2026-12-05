"""Taskfile.app.yml follows the tiers an application passes on the include (issue #303).

An application sets `CLIENT_DIR` / `SERVER_DIR` and nothing else, as the file's header documents.
`DART_ROOTS` and `APP_SERVER_MODULE` default to those two, and a default written in the file's global
`vars:` map reads the OTHER var's default (`client`, `server`), not what the include passed. Measured
before the fix: with `CLIENT_DIR: app` and a `client/` that also exists, `verify:design-imports`
printed `ok` over a clean `client/` while `app/` imported `package:flutter/material.dart`.

Runs the real `task` and the real Taskfile.app.yml from a throwaway application tree. A stub `mvnw`
records the pom it was pointed at, so the server tasks are observed without compiling anything.
Skipped when go-task is not installed.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

STUB_MVNW = """#!/bin/sh
echo "mvnw $*" >> "$STUB_LOG"
"""
PUBSPEC = "name: {name}\nenvironment:\n  sdk: ^3.0.0\n"
CLEAN = "void main() {}\n"
MATERIAL = "import 'package:flutter/material.dart';\nvoid main() {}\n"


@unittest.skipUnless(shutil.which("task"), "go-task is not installed")
class IncludeTiersReachTheDefaults(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()

        # A copy of jZen, so the stub mvnw sits where `{{.JZEN_DIR}}/server/mvnw` looks for it.
        self.jzen = base / "jzen"
        self.jzen.mkdir()
        shutil.copy(REPO / "Taskfile.app.yml", self.jzen)
        mvnw = self.jzen / "server" / "mvnw"
        mvnw.parent.mkdir()
        mvnw.write_text(STUB_MVNW)
        mvnw.chmod(0o755)
        # The gates are run from the framework checkout's scripts, as `{{.JZEN_DIR}}/scripts/...`.
        shutil.copytree(REPO / "scripts", self.jzen / "scripts",
                        ignore=shutil.ignore_patterns("tests", "__pycache__"))

        self.app = base / "app"
        self.app.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=self.app, check=True, capture_output=True)
        self.log = base / "mvnw.log"
        self.env = {**os.environ, "STUB_LOG": str(self.log)}

    # -- helpers --------------------------------------------------------------------------------

    def include(self, **include_vars: str) -> None:
        """Write the application's Taskfile.yml: the include, with exactly these vars."""
        vars_yaml = "".join(f"      {k}: '{v}'\n" for k, v in include_vars.items())
        (self.app / "Taskfile.yml").write_text(
            "version: '3'\nincludes:\n  zen:\n"
            f"    taskfile: {self.jzen / 'Taskfile.app.yml'}\n"
            f"    vars:\n{vars_yaml}"
            # `guard:web` is internal, so a test reaches it through a task of the application's own.
            "tasks:\n  web:\n    cmds:\n      - task: zen:guard:web\n        vars: {PLATFORM: web}\n"
        )

    def package(self, rel: str, main: str = CLEAN) -> None:
        pkg = self.app / rel
        (pkg / "lib").mkdir(parents=True, exist_ok=True)
        (pkg / "pubspec.yaml").write_text(PUBSPEC.format(name="pkg"))
        (pkg / "lib" / "main.dart").write_text(main)

    def pom(self, rel: str) -> None:
        (self.app / rel).mkdir(parents=True, exist_ok=True)
        (self.app / rel / "pom.xml").write_text("<project/>")

    def task(self, *args: str) -> subprocess.CompletedProcess:
        # The gates read `git ls-files`, so what the test wrote has to be tracked.
        subprocess.run(["git", "add", "-A"], cwd=self.app, check=True, capture_output=True)
        return subprocess.run(["task", *args], cwd=self.app, env=self.env,
                              capture_output=True, text=True, timeout=120)

    def mvnw_calls(self) -> list[str]:
        return self.log.read_text().splitlines() if self.log.exists() else []

    # -- DART_ROOTS follows CLIENT_DIR ----------------------------------------------------------

    def test_gate_scans_client_dir_even_when_a_default_client_dir_exists(self) -> None:
        # The green-over-the-wrong-tree case: `client/` is clean and exists, `app/` is not clean.
        self.package("client")
        self.package("app", MATERIAL)
        self.include(CLIENT_DIR="app")
        r = self.task("zen:verify:design-imports")
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("app/lib/main.dart", r.stdout + r.stderr)

    def test_gate_passes_on_a_clean_client_dir_beside_a_dirty_default_one(self) -> None:
        # The other direction, so the test above cannot pass by failing on `client/` instead.
        self.package("client", MATERIAL)
        self.package("app")
        self.include(CLIENT_DIR="app")
        r = self.task("zen:verify:design-imports")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_client_dir_dot_is_scanned_not_refused(self) -> None:
        # `client: not a directory` is what a root-level application got.
        self.package(".", MATERIAL)
        self.include(CLIENT_DIR=".")
        r = self.task("zen:verify:design-imports")
        self.assertNotIn("not a directory", r.stdout + r.stderr)
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("lib/main.dart", r.stdout + r.stderr)

        (self.app / "lib" / "main.dart").write_text(CLEAN)
        r = self.task("zen:verify:design-imports")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_the_other_dart_root_gates_use_client_dir_too(self) -> None:
        self.include(CLIENT_DIR=".")
        self.package(".")
        for gate in ("zen:verify:widget-files", "zen:verify:save-file-entitlements"):
            with self.subTest(gate=gate):
                r = self.task(gate)
                self.assertNotIn("not a directory", r.stdout + r.stderr)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_explicit_dart_roots_still_wins(self) -> None:
        self.package("app", MATERIAL)
        self.package("other")
        self.include(CLIENT_DIR="app", DART_ROOTS="other")
        r = self.task("zen:verify:design-imports")
        self.assertEqual(r.returncode, 0, "DART_ROOTS=other must not scan app/\n" + r.stdout + r.stderr)

        self.include(CLIENT_DIR="app", DART_ROOTS="other app")
        r = self.task("zen:verify:design-imports")
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)

    # -- APP_SERVER_MODULE follows SERVER_DIR ---------------------------------------------------

    def test_server_tasks_look_in_server_dir(self) -> None:
        self.pom("backend")
        self.include(SERVER_DIR="backend")
        r = self.task("zen:deps:server")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("no server pom", r.stdout)
        self.assertTrue(
            any(c.startswith("mvnw") and f"-f {self.app}/backend/pom.xml" in c
                for c in self.mvnw_calls()),
            self.mvnw_calls(),
        )

    def test_a_missing_server_pom_names_server_dir_not_server(self) -> None:
        self.include(SERVER_DIR="backend")
        r = self.task("zen:deps:server")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no server pom at backend/pom.xml", r.stdout)
        self.assertNotIn("server/pom.xml", r.stdout.replace("backend/pom.xml", ""))

    def test_server_dir_dot_finds_a_root_pom(self) -> None:
        # A pom at the old default too, so "some pom was used" cannot pass for "the root one was".
        self.pom(".")
        self.pom("server")
        self.include(SERVER_DIR=".")
        r = self.task("zen:deps:server")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("no server pom", r.stdout)
        # The task writes `<root>/./pom.xml`, so compare resolved paths rather than strings.
        poms = [Path(c.split("-f ", 1)[1].split()[0]).resolve()
                for c in self.mvnw_calls() if "-f " in c]
        self.assertEqual(poms, [self.app / "pom.xml"], self.mvnw_calls())

    def test_explicit_app_server_module_still_wins(self) -> None:
        # A pom under SERVER_DIR must not be picked over the module the include named.
        self.pom("backend")
        self.pom("apps/demo/demo_server")
        self.include(SERVER_DIR="backend", APP_SERVER_MODULE="apps/demo/demo_server")
        r = self.task("zen:deps:server")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        poms = [c for c in self.mvnw_calls() if "-f " in c]
        self.assertEqual(len(poms), 1, poms)
        self.assertIn(f"{self.app}/apps/demo/demo_server/pom.xml", poms[0])

    def test_a_server_pom_at_server_dir_means_a_server_application(self) -> None:
        # The Local-vs-server decision (`guard:web`) reads the same var, so it must read the same
        # directory: with the default instead, a backend app was refused its web target.
        self.pom("backend")
        self.include(SERVER_DIR="backend")
        r = self.task("web")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("Local application", r.stdout + r.stderr)

        # The control: with no pom there, the same call is the refusal, naming the right path.
        (self.app / "backend" / "pom.xml").unlink()
        r = self.task("web")
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no server at backend/pom.xml", r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
