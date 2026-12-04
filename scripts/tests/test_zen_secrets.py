"""Tests for the one-secret-per-application script. Run by `task test:scripts`.

`gcloud` is a stub on PATH holding Secret Manager in a JSON file: secrets, each with versions that
a `destroy` really empties, and a log of every call with its stdin. The script is therefore run end
to end - its real command lines and its real ordering - against state that `set` changes, which is
what lets "exactly one enabled version is left" and "no value reached an argument list or the
output" be asserted rather than claimed. What no test here shows is that real Secret Manager agrees
with the stub's JSON shapes; the first `bundle` on a real project, followed by `check`, is that
evidence.

Written to the 3.9 floor, stdlib only.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS))

_spec = importlib.util.spec_from_file_location("zen_secrets", SCRIPTS / "zen-secrets.py")
zs = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = zs
_spec.loader.exec_module(zs)

PROJECT = "proj"
BUNDLE = "ZEN_SECRETS"

STUB = '''#!%(python)s
import json, os, sys
path = os.environ["FAKE_STATE"]
with open(path) as f:
    state = json.load(f)
argv = sys.argv[1:]
stdin = "" if sys.stdin.isatty() else sys.stdin.read()
state["calls"].append({"argv": argv, "stdin": stdin})
secrets = state["secrets"]
out = ""


def save():
    with open(path, "w") as f:
        json.dump(state, f)


def fail(message):
    print(message, file=sys.stderr)
    save()
    sys.exit(1)


def flag(prefix):
    return [a for a in argv if a.startswith(prefix)][0].split("=", 1)[1]


def add_version(name, data):
    versions = secrets.setdefault(name, [])
    versions.append({"id": str(len(versions) + 1), "state": "ENABLED", "data": data})


if argv[:2] == ["secrets", "list"]:
    out = json.dumps([{"name": "projects/1/secrets/" + n} for n in secrets])
elif argv[:3] == ["secrets", "versions", "access"]:
    name = flag("--secret=")
    live = [v for v in secrets.get(name, []) if v["state"] == "ENABLED"]
    if not live:
        fail("NOT_FOUND: " + name)
    out = live[-1]["data"]
elif argv[:3] == ["secrets", "versions", "list"]:
    out = json.dumps([{"name": "projects/1/secrets/%%s/versions/%%s" %% (argv[3], v["id"]),
                       "state": v["state"]} for v in secrets.get(argv[3], [])])
elif argv[:3] == ["secrets", "versions", "add"]:
    if state.get("fail_add"):
        fail("PERMISSION_DENIED")
    add_version(argv[3], stdin)
elif argv[:2] == ["secrets", "create"]:
    if argv[2] in secrets:
        fail("ALREADY_EXISTS: " + argv[2])
    add_version(argv[2], stdin)
elif argv[:3] == ["secrets", "versions", "destroy"]:
    if argv[3] in state.get("fail_destroy", []):
        fail("PERMISSION_DENIED")
    for v in secrets[flag("--secret=")]:
        if v["id"] == argv[3]:
            v["state"] = "DESTROYED"
            v["data"] = ""
else:
    fail("stub gcloud: unhandled " + " ".join(argv))
save()
sys.stdout.write(out)
'''

GOOD = {
    "SUPABASE_KEY": "sb-key", "DB_URL": "jdbc:postgresql://h:5432/postgres",
    "DB_USERNAME": "postgres.ref", "DB_PASSWORD": "pw", "SMTP_USERNAME": "smtp-user",
    "SMTP_PASSWORD": "smtp-pw", "ZEN_JOBS_TRIGGER_TOKEN": "tok+en/==",
}


class Env(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        root = Path(self.dir.name)
        stub = root / "gcloud"
        stub.write_text(STUB % {"python": sys.executable})
        stub.chmod(stub.stat().st_mode | stat.S_IEXEC)
        self.state_path = root / "state.json"
        self.state = {"calls": [], "secrets": {}}
        self._saved = (os.environ.get("PATH", ""), os.environ.get("FAKE_STATE"))
        os.environ["PATH"] = "%s%s%s" % (root, os.pathsep, self._saved[0])
        os.environ["FAKE_STATE"] = str(self.state_path)
        self.addCleanup(self._restore)
        self.write_state()

    def _restore(self):
        os.environ["PATH"] = self._saved[0]
        if self._saved[1] is None:
            os.environ.pop("FAKE_STATE", None)
        else:
            os.environ["FAKE_STATE"] = self._saved[1]

    def write_state(self):
        self.state_path.write_text(json.dumps(self.state))

    def load(self):
        return json.loads(self.state_path.read_text())

    def put_bundle(self, entries, name=BUNDLE):
        self.state["secrets"][name] = [
            {"id": "1", "state": "ENABLED", "data": zs.render(entries)}]
        self.write_state()

    def put_per_key(self, entries):
        for k, v in entries.items():
            self.state["secrets"][k] = [{"id": "1", "state": "ENABLED", "data": v}]
        self.write_state()

    def run_cli(self, *args, stdin=""):
        out, err = io.StringIO(), io.StringIO()
        saved_in = sys.stdin
        sys.stdin = io.StringIO(stdin)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = zs.main([args[0], "--project=" + PROJECT] + list(args[1:]))
        finally:
            sys.stdin = saved_in
        return code, out.getvalue(), err.getvalue()

    def enabled(self, name=BUNDLE):
        return [v for v in self.load()["secrets"][name] if v["state"] == "ENABLED"]

    def bundle_now(self):
        return zs.parse(self.enabled()[-1]["data"])


class Escaping(unittest.TestCase):
    CASES = [
        "plain", "back\\slash", "two\\\\", "trailing\\", "a=b=c", "k: v", "# not a comment",
        "! not either", "  leading", "trailing  ", "   ", "mid dle", "unicode-\u00e9\u4e2d",
        "tok+en/==", "dollar$alone", "brace{x}", "\\ already", "a\\ ",
    ]

    def test_every_awkward_value_round_trips(self):
        for value in self.CASES:
            with self.subTest(value=value):
                text = zs.render({"K": value})
                self.assertEqual({"K": value}, zs.parse(text))

    def test_a_backslash_is_doubled_and_edge_spaces_escaped(self):
        self.assertEqual("K=a\\\\b\n", zs.render({"K": "a\\b"}))
        self.assertEqual("K=\\ x\\ \n", zs.render({"K": " x "}))

    def test_a_newline_or_control_character_is_refused(self):
        for value in ("a\nb", "a\rb", "a\tb", "a\x00b"):
            with self.subTest(value=value), self.assertRaises(zs.SecretsError):
                zs.render({"K": value})

    def test_an_expression_is_refused_because_quarkus_would_expand_it(self):
        with self.assertRaises(zs.SecretsError):
            zs.render({"K": "x${OTHER}y"})

    def test_the_refusal_names_the_key_and_not_the_value(self):
        try:
            zs.render({"DB_PASSWORD": "hunter2\nmore"})
        except zs.SecretsError as exc:
            self.assertIn("DB_PASSWORD", str(exc))
            self.assertNotIn("hunter2", str(exc))
        else:
            self.fail("a newline was accepted")

    def test_comments_and_blank_lines_are_skipped_and_an_unknown_escape_is_an_error(self):
        self.assertEqual({"A": "1"}, zs.parse("# c\n\n! c\nA=1\n"))
        with self.assertRaises(zs.SecretsError):
            zs.parse("A=\\n\n")
        with self.assertRaises(zs.SecretsError):
            zs.parse("not a property\n")


class Bundle(Env):
    def test_builds_the_bundle_from_the_per_key_secrets(self):
        self.put_per_key(GOOD)
        code, out, err = self.run_cli("bundle")
        self.assertEqual(0, code, err)
        self.assertEqual(GOOD, self.bundle_now())
        create = [c for c in self.load()["calls"] if c["argv"][:2] == ["secrets", "create"]]
        self.assertEqual(1, len(create))
        self.assertEqual(BUNDLE, create[0]["argv"][2])

    def test_takes_the_privilege_pair_when_both_exist_and_refuses_when_only_one_does(self):
        self.put_per_key(dict(GOOD, APP_DB_USERNAME="zen_runtime.ref", APP_DB_PASSWORD="p2"))
        self.assertEqual(0, self.run_cli("bundle")[0])
        self.assertEqual("zen_runtime.ref", self.bundle_now()["APP_DB_USERNAME"])

    def test_only_one_of_the_pair_is_an_error_and_creates_nothing(self):
        self.put_per_key(dict(GOOD, APP_DB_USERNAME="zen_runtime.ref"))
        code, _, err = self.run_cli("bundle")
        self.assertEqual(1, code)
        self.assertIn("APP_DB_USERNAME", err)
        self.assertNotIn(BUNDLE, self.load()["secrets"])

    def test_it_is_built_once(self):
        self.put_per_key(GOOD)
        self.put_bundle(GOOD)
        code, _, err = self.run_cli("bundle")
        self.assertEqual(1, code)
        self.assertIn("already exists", err)

    def test_a_missing_source_secret_fails_and_creates_nothing(self):
        partial = dict(GOOD)
        del partial["SMTP_PASSWORD"]
        self.put_per_key(partial)
        code, _, err = self.run_cli("bundle")
        self.assertEqual(1, code)
        self.assertIn("SMTP_PASSWORD", err)
        self.assertNotIn(BUNDLE, self.load()["secrets"])

    def test_a_custom_secret_name_and_explicit_names(self):
        self.put_per_key({"A": "1", "B": "two\\"})
        code, _, err = self.run_cli("bundle", "A", "B", "--secret=APP_BUNDLE")
        self.assertEqual(0, code, err)
        self.assertEqual({"A": "1", "B": "two\\"},
                         zs.parse(self.enabled("APP_BUNDLE")[-1]["data"]))


class Check(Env):
    def test_passes_when_every_required_key_is_present(self):
        self.put_bundle(GOOD)
        code, out, _ = self.run_cli("check")
        self.assertEqual(0, code)

    def test_a_missing_key_fails_naming_the_key_and_no_value(self):
        broken = dict(GOOD)
        del broken["SMTP_PASSWORD"]
        broken["DB_PASSWORD"] = ""
        self.put_bundle(broken)
        code, out, err = self.run_cli("check")
        self.assertEqual(1, code)
        self.assertIn("SMTP_PASSWORD", err)
        self.assertIn("DB_PASSWORD", err)
        for value in broken.values():
            if value:
                self.assertNotIn(value, out + err)

    def test_the_privilege_pair_is_all_or_nothing(self):
        self.put_bundle(dict(GOOD, APP_DB_USERNAME="u"))
        code, _, err = self.run_cli("check")
        self.assertEqual(1, code)
        self.assertIn("APP_DB_PASSWORD", err)
        self.assertNotIn("APP_DB_USERNAME ", err.split("missing:")[1])
        self.put_bundle(dict(GOOD, APP_DB_USERNAME="u", APP_DB_PASSWORD="p"))
        self.assertEqual(0, self.run_cli("check")[0])

    def test_require_replaces_the_default_list(self):
        self.put_bundle({"ONLY": "1"})
        self.assertEqual(0, self.run_cli("check", "--require=ONLY", "--together=")[0])
        self.assertEqual(1, self.run_cli("check", "--require=ONLY,OTHER", "--together=")[0])

    def test_a_missing_bundle_is_an_error(self):
        code, _, err = self.run_cli("check")
        self.assertEqual(1, code)
        self.assertIn(BUNDLE, err)


class HasAndGet(Env):
    def test_has_is_an_exit_code_and_prints_nothing(self):
        self.put_bundle(dict(GOOD, APP_DB_USERNAME="u", APP_DB_PASSWORD="p"))
        self.assertEqual((0, "", ""), self.run_cli("has", "APP_DB_USERNAME", "APP_DB_PASSWORD"))
        self.assertEqual((1, "", ""), self.run_cli("has", "APP_DB_USERNAME", "NOPE"))

    def test_has_says_2_when_the_bundle_cannot_be_read_so_it_is_not_taken_for_off(self):
        code, out, err = self.run_cli("has", "APP_DB_USERNAME")
        self.assertEqual((2, ""), (code, out))
        self.assertIn(BUNDLE, err)

    def test_get_prints_exactly_the_value_with_its_awkward_characters(self):
        awkward = {"K": "  a\\b=c # d  "}
        self.put_bundle(awkward)
        code, out, _ = self.run_cli("get", "K")
        self.assertEqual((0, "  a\\b=c # d  "), (code, out))

    def test_get_of_a_missing_key_names_it(self):
        self.put_bundle(GOOD)
        code, out, err = self.run_cli("get", "NOPE")
        self.assertEqual((1, ""), (code, out))
        self.assertIn("NOPE", err)


class SetKey(Env):
    def test_adds_a_version_then_leaves_exactly_one_enabled(self):
        self.put_bundle(GOOD)
        # Two earlier versions already alive: the state the old behaviour would have left billing.
        self.state = self.load()
        self.state["secrets"][BUNDLE].append(
            {"id": "2", "state": "ENABLED", "data": zs.render(GOOD)})
        self.state["secrets"][BUNDLE].append(
            {"id": "3", "state": "DISABLED", "data": zs.render(GOOD)})
        self.write_state()
        code, out, err = self.run_cli("set", "DB_PASSWORD", stdin="new pw\\1\n")
        self.assertEqual(0, code, err)
        live = self.enabled()
        self.assertEqual(1, len(live))
        self.assertEqual("4", live[0]["id"])
        self.assertEqual("new pw\\1", zs.parse(live[0]["data"])["DB_PASSWORD"])
        # Every other key survived the rewrite.
        self.assertEqual(dict(GOOD, DB_PASSWORD="new pw\\1"), self.bundle_now())
        self.assertEqual({"1": "DESTROYED", "2": "DESTROYED", "3": "DESTROYED", "4": "ENABLED"},
                         {v["id"]: v["state"] for v in self.load()["secrets"][BUNDLE]})

    def test_the_new_version_is_added_before_any_old_one_is_destroyed(self):
        self.put_bundle(GOOD)
        self.run_cli("set", "DB_PASSWORD", stdin="x")
        verbs = [c["argv"][2] for c in self.load()["calls"]
                 if c["argv"][:2] == ["secrets", "versions"] and c["argv"][2] in ("add", "destroy")]
        self.assertEqual(["add", "destroy"], verbs)

    def test_a_failed_destroy_is_not_swallowed(self):
        self.put_bundle(GOOD)
        self.state = self.load()
        self.state["fail_destroy"] = ["1"]
        self.write_state()
        code, _, err = self.run_cli("set", "DB_PASSWORD", stdin="x")
        self.assertEqual(1, code)
        self.assertIn("older version(s) 1 of %s could not be destroyed" % BUNDLE, err)
        self.assertIn("keep billing", err)

    def test_a_failed_add_destroys_nothing_and_leaves_the_old_value_serving(self):
        self.put_bundle(GOOD)
        self.state = self.load()
        self.state["fail_add"] = True
        self.write_state()
        code, _, err = self.run_cli("set", "DB_PASSWORD", stdin="x")
        self.assertEqual(1, code)
        self.assertFalse([c for c in self.load()["calls"] if c["argv"][2:3] == ["destroy"]])
        self.assertEqual(GOOD, self.bundle_now())
        self.assertEqual(1, len(self.enabled()))

    def test_creates_the_bundle_when_there_is_none(self):
        code, _, err = self.run_cli("set", "SUPABASE_KEY", stdin="k\n")
        self.assertEqual(0, code, err)
        self.assertEqual({"SUPABASE_KEY": "k"}, self.bundle_now())

    def test_a_newline_inside_the_value_changes_nothing(self):
        self.put_bundle(GOOD)
        code, _, err = self.run_cli("set", "DB_PASSWORD", stdin="a\nb\n")
        self.assertEqual(1, code)
        self.assertEqual(1, len(self.load()["secrets"][BUNDLE]))
        self.assertNotIn("a\nb", err)

    def test_an_empty_value_is_refused(self):
        self.put_bundle(GOOD)
        self.assertEqual(1, self.run_cli("set", "DB_PASSWORD", stdin="\n")[0])
        self.assertEqual(GOOD, self.bundle_now())

    def test_a_key_that_is_not_a_name_is_refused_by_the_parser(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            zs.main(["set", "--project=" + PROJECT, "BAD KEY"])


class NoValueLeaks(Env):
    SECRETS = ("S3cr3t-pw", "tok-en-value", "api-key-123")

    def test_no_command_but_get_prints_a_value_or_passes_one_as_an_argument(self):
        entries = dict(GOOD, DB_PASSWORD=self.SECRETS[0], ZEN_JOBS_TRIGGER_TOKEN=self.SECRETS[1],
                       SMTP_PASSWORD=self.SECRETS[2])
        self.put_per_key(entries)
        outputs = []
        outputs.append(self.run_cli("bundle"))
        outputs.append(self.run_cli("check"))
        outputs.append(self.run_cli("has", "DB_PASSWORD"))
        outputs.append(self.run_cli("set", "SMTP_PASSWORD", stdin=self.SECRETS[2] + "-2\n"))
        for code, out, err in outputs:
            for value in self.SECRETS:
                self.assertNotIn(value, out)
                self.assertNotIn(value, err)
        for call in self.load()["calls"]:
            for value in self.SECRETS + (self.SECRETS[2] + "-2",):
                self.assertFalse(any(value in a for a in call["argv"]),
                                 "a value reached a gcloud argument list: %s" % call["argv"])

    def test_a_gcloud_failure_does_not_print_stdin(self):
        self.put_bundle(GOOD)
        self.state = self.load()
        self.state["fail_destroy"] = ["1"]
        self.write_state()
        _, out, err = self.run_cli("set", "DB_PASSWORD", stdin="leaky-value\n")
        self.assertNotIn("leaky-value", out + err)


if __name__ == "__main__":
    unittest.main()
