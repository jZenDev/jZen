"""One Secret Manager secret per application: build it, rotate a key in it, check it, read from it.

Run by `task zen:secrets:bundle|set|check|get` (Taskfile.app.yml), which carries the operator-facing
contract (`task zen:secrets:set --summary`); this docstring is about the implementation. The
decision is ADR-091.

WHY ONE SECRET. Secret Manager bills per active secret VERSION, so an application that bound one
secret per environment variable paid for nine of them. The application's secrets are instead one
`.properties` file, stored as a single secret and mounted by Cloud Run at
`/work/config/application.properties`, which Quarkus reads at runtime by itself (config source
ordinal 260, above the jar's `application.properties` and below environment variables). Nothing in
the application changes: `${DB_PASSWORD}` resolves against any source.

Subcommands, all taking `--project` and `--secret` (default ZEN_SECRETS):

  bundle [NAME ...]  Build the bundle ONCE from existing per-key secrets, each named for its key.
                     Refuses if the bundle exists. With no NAME it takes the seven keys an
                     application needs and, when both exist, the APP_DB_* pair.
  set KEY            Read the value from stdin (one trailing newline is dropped), add it to the
                     bundle as a new version, then DESTROY every older version. Creates the bundle
                     if there is none.
  check              Fail, naming the missing KEYS (never a value), unless every required key is
                     present and non-empty and the `--together` keys are all present or all absent.
  has KEY [KEY ...]  Exit 0 if every key is present and non-empty, 1 if not, 2 if the bundle could
                     not be read. Prints nothing on 0 and 1; it is how a task decides a feature
                     that is on when its keys are in the bundle, and the 2 keeps "could not
                     tell" from reading as "off".
  get KEY            Print the one value, with no trailing newline. The only command that prints a
                     value, because a script has to be able to read it.

THE FORMAT. A Java properties file, because that is what Quarkus parses. `\\` is the only escape this
script writes: a backslash is doubled, and a leading or trailing space is written `\\ ` (Java drops
leading whitespace from a value, and a reader may trim trailing). A value with a newline or any other
control character is REFUSED, not escaped: it would need `\\n`, and a bundle that only this script
can read back is a second format. A value containing `${` is refused too, because Quarkus expands it
as a reference to another property. Reading back accepts exactly what writing produces, and a
backslash followed by anything else is an error that names the key.

THE BUNDLE IS SCRIPT-OWNED. `set` parses the whole file and writes it back in the script's own
layout: sorted keys, `KEY=value`, no comments. A hand edit that uses `KEY = value`, a `:` separator
or a comment is read where it can be and is NOT preserved by the next `set`. Change a value with
`set`, not in the console.

WHY THE VERSIONS ARE DESTROYED. Changing one value adds a new version of the whole bundle, and every
older ENABLED or DISABLED version keeps billing; a destroyed one does not. So `set` adds first and
destroys after, which means a failure between the two leaves the old value serving rather than no
value, and it exits non-zero naming the versions still alive.

Values reach `gcloud` only on its stdin and never in an argument list, so they are not in the
process table. Nothing prints a value except `get`, errors included: they carry key names.

Stdlib only, written to the 3.9 floor (ADR-032).
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from typing import Dict, List, Optional, Sequence

DEFAULT_SECRET = "ZEN_SECRETS"

# What an application cannot boot without in %prod: the Supabase key, the DDL database credentials
# and URL, the SMTP login, and the token that guards the scheduler endpoint.
REQUIRED_KEYS = (
    "SUPABASE_KEY", "DB_URL", "DB_USERNAME", "DB_PASSWORD",
    "SMTP_USERNAME", "SMTP_PASSWORD", "ZEN_JOBS_TRIGGER_TOKEN",
)
# The least-privilege role (ADR-031): optional, but a half-configured pair would serve with one
# role's name and the other role's password, so they are present together or not at all.
TOGETHER_KEYS = ("APP_DB_USERNAME", "APP_DB_PASSWORD")

KEY_SHAPE = re.compile(r"[A-Za-z_][A-Za-z0-9_.]*")
SECRET_SHAPE = re.compile(r"[A-Za-z][A-Za-z0-9_-]*")
PROJECT_SHAPE = re.compile(r"[a-z][a-z0-9-]*")
CONTROL = re.compile(r"[\x00-\x1f\x7f]")


class SecretsError(Exception):
    """Something an operator can act on. The message carries key names, never a value."""


# ──────────────────────────────── the properties format ────────────────────────────────


def escape_value(key: str, value: str) -> str:
    """The properties text for one value, or SecretsError if it cannot be stored faithfully."""
    if CONTROL.search(value):
        raise SecretsError(
            "the value for %s contains a newline or another control character, which this bundle "
            "does not store. A trailing newline in a source secret is the usual cause: recreate "
            "that secret without it, e.g. printf '%%s' \"$VALUE\" | gcloud secrets versions add "
            "%s --data-file=-" % (key, key))
    if "${" in value:
        raise SecretsError(
            "the value for %s contains '${', which Quarkus would expand as a reference to another "
            "property" % key)
    # Only the spaces at the two ends need an escape; an all-space value is all "leading".
    core = value.strip(" ")
    lead = len(value) - len(value.lstrip(" "))
    trail = len(value) - len(value.rstrip(" ")) if core else 0
    return "\\ " * lead + core.replace("\\", "\\\\") + "\\ " * trail


def unescape_value(key: str, text: str) -> str:
    out: List[str] = []
    i = 0
    while i < len(text):
        c = text[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        if i + 1 >= len(text) or text[i + 1] not in "\\ ":
            raise SecretsError("the stored value for %s has an escape this script does not write" % key)
        out.append(text[i + 1])
        i += 2
    return "".join(out)


def render(entries: Dict[str, str]) -> str:
    for key in entries:
        if not KEY_SHAPE.fullmatch(key):
            raise SecretsError("%r is not a valid key name" % key)
    return "".join("%s=%s\n" % (k, escape_value(k, entries[k])) for k in sorted(entries))


def parse(text: str) -> Dict[str, str]:
    entries: Dict[str, str] = {}
    for number, line in enumerate(text.split("\n"), 1):
        if not line.strip() or line.lstrip().startswith(("#", "!")):
            continue
        key, sep, raw = line.partition("=")
        key = key.strip()
        if not sep or not KEY_SHAPE.fullmatch(key):
            raise SecretsError("line %d of the bundle is not KEY=value" % number)
        entries[key] = unescape_value(key, raw)
    return entries


# ──────────────────────────────── gcloud ────────────────────────────────


def gcloud(args: Sequence[str], stdin: Optional[str] = None) -> str:
    """Run gcloud with `args` as list elements; stdout on success, SecretsError on a non-zero exit."""
    cmd = ["gcloud"] + list(args)
    try:
        # No stdin means DEVNULL, not the caller's: gcloud must never wait on, or read, the value
        # `set` took from this process's own stdin.
        proc = subprocess.run(cmd, input=stdin, capture_output=True, text=True,
                              stdin=None if stdin is not None else subprocess.DEVNULL)
    except FileNotFoundError:
        raise SecretsError("gcloud is not on PATH.")
    if proc.returncode != 0:
        raise SecretsError("`%s` exited %d: %s" % (" ".join(cmd), proc.returncode, proc.stderr.strip()))
    return proc.stdout


def secret_exists(a: argparse.Namespace) -> bool:
    return exists(a.project, a.secret)


def exists(project: str, name: str) -> bool:
    listing = json.loads(gcloud(["secrets", "list", "--project=" + project, "--format=json"]) or "[]")
    return any(item.get("name", "").rsplit("/", 1)[-1] == name for item in listing)


def read_secret(project: str, name: str) -> str:
    return gcloud(["secrets", "versions", "access", "latest", "--secret=" + name,
                   "--project=" + project])


def read_bundle(a: argparse.Namespace) -> Dict[str, str]:
    if not secret_exists(a):
        raise SecretsError("secret %s does not exist in project %s; build it with "
                           "`zen:secrets:bundle` or create it with `zen:secrets:set`."
                           % (a.secret, a.project))
    return parse(read_secret(a.project, a.secret))


def present(entries: Dict[str, str], keys: Sequence[str]) -> List[str]:
    return [k for k in keys if entries.get(k, "") != ""]


# ──────────────────────────────── subcommands ────────────────────────────────


def cmd_bundle(a: argparse.Namespace) -> int:
    if secret_exists(a):
        raise SecretsError("secret %s already exists in project %s. `bundle` builds it once; change "
                           "a value with `zen:secrets:set`. If an earlier `bundle` was interrupted "
                           "and left it half-created, delete it first: `gcloud secrets delete %s "
                           "--project=%s`, then run `bundle` again."
                           % (a.secret, a.project, a.secret, a.project))
    names = list(a.names)
    if not names:
        names = list(REQUIRED_KEYS)
        extra = [k for k in TOGETHER_KEYS if exists(a.project, k)]
        if len(extra) == 1:
            raise SecretsError("only %s exists of the pair %s; create the other or delete it first"
                               % (extra[0], "/".join(TOGETHER_KEYS)))
        names += extra
    entries = {}
    for name in names:
        if not KEY_SHAPE.fullmatch(name):
            raise SecretsError("%r is not a valid key name" % name)
        entries[name] = read_secret(a.project, name)
    text = render(entries)
    if parse(text) != entries:
        raise SecretsError("the bundle did not read back as it was written; nothing was created")
    gcloud(["secrets", "create", a.secret, "--project=" + a.project, "--data-file=-"], stdin=text)
    print("created %s in %s with %d keys: %s" % (a.secret, a.project, len(entries), " ".join(sorted(entries))))
    return 0


def cmd_set(a: argparse.Namespace) -> int:
    value = sys.stdin.read()
    if value.endswith("\n"):
        value = value[:-1]
    if value == "":
        raise SecretsError("the value for %s is empty; refusing to store it" % a.key)
    if secret_exists(a):
        entries = parse(read_secret(a.project, a.secret))
        before = gcloud(["secrets", "versions", "list", a.secret, "--project=" + a.project,
                         "--format=json"])
        old = [v["name"].rsplit("/", 1)[-1] for v in json.loads(before or "[]")
               if v.get("state", "ENABLED") in ("ENABLED", "DISABLED")]
        entries[a.key] = value
        text = render(entries)
        gcloud(["secrets", "versions", "add", a.secret, "--project=" + a.project,
                "--data-file=-"], stdin=text)
    else:
        old = []
        entries = {a.key: value}
        gcloud(["secrets", "create", a.secret, "--project=" + a.project, "--data-file=-"],
               stdin=render(entries))
    stuck = []
    for version in old:
        try:
            gcloud(["secrets", "versions", "destroy", version, "--secret=" + a.secret,
                    "--project=" + a.project, "--quiet"])
        except SecretsError as exc:
            stuck.append(version)
            print(str(exc), file=sys.stderr)
    if stuck:
        raise SecretsError("%s was stored, but older version(s) %s of %s could not be destroyed and "
                           "keep billing; destroy them with `gcloud secrets versions destroy`."
                           % (a.key, ", ".join(stuck), a.secret))
    print("set %s in %s; %d older version(s) destroyed" % (a.key, a.secret, len(old)))
    return 0


def cmd_check(a: argparse.Namespace) -> int:
    entries = read_bundle(a)
    required = [k for k in a.require.split(",") if k]
    together = [k for k in a.together.split(",") if k]
    missing = [k for k in required if entries.get(k, "") == ""]
    have = present(entries, together)
    if together and 0 < len(have) < len(together):
        missing += [k for k in together if k not in have]
    if missing:
        raise SecretsError("%s in project %s is missing: %s" % (a.secret, a.project, " ".join(missing)))
    print("%s in %s has every required key (%d keys)" % (a.secret, a.project, len(entries)))
    return 0


def cmd_has(a: argparse.Namespace) -> int:
    entries = read_bundle(a)
    return 0 if len(present(entries, a.keys)) == len(a.keys) else 1


def cmd_get(a: argparse.Namespace) -> int:
    entries = read_bundle(a)
    if entries.get(a.key, "") == "":
        raise SecretsError("%s in project %s has no %s" % (a.secret, a.project, a.key))
    sys.stdout.write(entries[a.key])
    return 0


# ──────────────────────────────── command line ────────────────────────────────


def _shaped(shape: "re.Pattern[str]", kind: str):
    def parse_value(value: str) -> str:
        if not shape.fullmatch(value):
            raise argparse.ArgumentTypeError("%r is not a valid %s name" % (value, kind))
        return value
    return parse_value


def parse_args(argv: Optional[Sequence[str]]) -> argparse.Namespace:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--project", required=True, type=_shaped(PROJECT_SHAPE, "project"))
    common.add_argument("--secret", default=DEFAULT_SECRET, type=_shaped(SECRET_SHAPE, "secret"))
    key = _shaped(KEY_SHAPE, "key")

    p = argparse.ArgumentParser(prog="zen-secrets.py", description=__doc__.split("\n")[0])
    sub = p.add_subparsers(dest="command", required=True)
    b = sub.add_parser("bundle", parents=[common], help="build the bundle once from per-key secrets")
    b.add_argument("names", nargs="*", type=key)
    b.set_defaults(run=cmd_bundle)
    s = sub.add_parser("set", parents=[common], help="set one key from stdin, destroying older versions")
    s.add_argument("key", type=key)
    s.set_defaults(run=cmd_set)
    c = sub.add_parser("check", parents=[common], help="fail naming the missing keys")
    c.add_argument("--require", default=",".join(REQUIRED_KEYS))
    c.add_argument("--together", default=",".join(TOGETHER_KEYS))
    c.set_defaults(run=cmd_check)
    h = sub.add_parser("has", parents=[common], help="exit 0 if every key is present")
    h.add_argument("keys", nargs="+", type=key)
    h.set_defaults(run=cmd_has)
    g = sub.add_parser("get", parents=[common], help="print one value")
    g.add_argument("key", type=key)
    g.set_defaults(run=cmd_get)
    return p.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    a = parse_args(argv)
    try:
        return a.run(a)
    except SecretsError as exc:
        print("zen-secrets: %s" % exc, file=sys.stderr)
        return 2 if a.command == "has" else 1
    except ValueError as exc:
        print("zen-secrets: gcloud printed output that is not JSON (%s)" % exc, file=sys.stderr)
        return 2 if a.command == "has" else 1


if __name__ == "__main__":
    sys.exit(main())
