#!/usr/bin/env python3
"""Fail if a client package reaches past the jZen backend. Run by `task verify:boundaries`.

WHAT this enforces and WHY it is a gate is in the Taskfile's `verify:boundaries` summary, which is
the operator-facing contract and stays there (`task verify:boundaries --summary`). This docstring
covers only HOW, and the two things about the how that are worth knowing.

**Why this is Python and the launchers beside it are sh** (STANDARDS "Scripting", ADR-032): the
three checks below read source and return a verdict, which is Rule 3 work. In sh they were a nest
of `grep` pipelines feeding an `awk` program that stripped comments by field-splitting on `:` —
correct, but not correct *by inspection*, which is the property a gate most needs. The TypeScript
half made the point sharper still: a template literal is the most natural way to write a URL there,
so the quote set has to include a backtick, and a backtick cannot be *typed* into a sh gate because
it is command substitution before `grep` ever sees it. It had to be built as `$(printf '\140')`.
Here it is a character in a character class.

**Both languages, one rule.** Each check spans Dart (`client/*/lib`, `apps/*/*/lib`) and TypeScript
(`admin/src`, `apps/*/*_admin/src`), because the admin panel is a client: react-admin is a browser
application holding a session cookie, and a panel that reached the provider directly would break
the same property in the same silent way.

**The defect this conversion closes.** The sh version ended every scan with `2>/dev/null … ||
true`. That is load-bearing in sh, because a glob matching nothing is an error there — but it also
means a stale glob produces no hits, and no hits is indistinguishable from a clean repository. Rename
a directory under `client/` and the gate reports success having examined nothing, forever, in
exactly the silent way STANDARDS "Failures surface; nothing is swallowed" forbids. So the scopes
here are resolved first and a scope that matches nothing is itself a failure. `test:client`'s
`found=0` guard is the same instinct in sh; this is that guard made unavoidable.

Written to the 3.9 floor, stdlib only.
"""

from __future__ import annotations

import re
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lib  # noqa: E402  (sibling module; sys.path is set immediately above)

# Where a client lives. `client/*/lib` is a framework package's source, `apps/*/*/lib` an
# application's — test directories are deliberately outside both, since a test server's URL is not
# a call the product makes.
DART_LIB_SCOPES = ("client/*/lib", "apps/*/*/lib")

# THE ADMIN PANEL IS A CLIENT, and scoped exactly the way the Dart side is: source only, generated
# output excluded, tests excluded. react-admin is a browser application holding a session cookie,
# and `@supabase/supabase-js` is one `pnpm add` away and better documented than the Dart SDK — a
# panel that talked to the provider directly would break the same property in the same silent way.
TS_SRC_SCOPES = ("admin/src", "apps/*/*_admin/src")

# Check A reads dependency manifests, which are not under `lib/` or `src/`, so it scans separately.
PUBSPEC_ROOTS = ("client", "apps")
TS_PACKAGE_GLOBS = ("admin/package.json", "apps/*/*_admin/package.json")

# Generated code is exempt on both sides: it is a derived artifact, and editing it is already a
# defect the contract-sync gate catches (CLAUDE.md, "A tracked generated file is never
# hand-edited"). Dart marks it by directory, TypeScript by filename.
GENERATED_DIR = "/generated/"
GENERATED_TS_SUFFIX = ".generated.ts"

# The two files allowed to name the API base, and the reason check C can be strict everywhere else.
# `config.ts` is the TypeScript analogue of `zen_identity_config.dart`; it resolves to a relative
# `/api/v1` today, so the exemption belongs to the file's role rather than to what it contains.
DART_CONFIG_FILE = "zen_identity_config.dart"
TS_CONFIG_SUFFIX = "_admin/src/config.ts"

PROVIDER_SDK_DART = re.compile(
    r"^[ \t]{2}(supabase|gotrue|postgrest|realtime_client|storage_client|functions_client)"
    r"[a-z_]*[ \t]*:"
)
PROVIDER_SDK_TS = re.compile(
    r"^\s*\"(@supabase/[^\"]+|gotrue[^\"]*|postgrest[^\"]*|realtime-js|storage-js|functions-js)\"\s*:"
)
PROVIDER_SECRET = re.compile(
    r"supabase\.co|:54321|apikey|anon_key|service_role|SUPABASE_(URL|KEY)", re.IGNORECASE
)
ABSOLUTE_URL_DART = re.compile(r"['\"]https?://")
# The quote set gains the template literal's backtick, which is how a URL would most naturally be
# written in TypeScript. In sh this delimiter had to be built with `printf '\140'` rather than
# typed, because a literal backtick is command substitution before grep ever sees it.
ABSOLUTE_URL_TS = re.compile(r"['\"`]https?://")
DART_COMMENT = re.compile(r"^\s*//")
# A package's test helpers for the packages that depend on it live in its `lib/testing.dart`
# (`package:http/testing.dart` is the precedent). Check D lets no library source depend on test
# support: not on `package:<p>/testing.dart`, and not on any file a `testing.dart` exports (the
# package's own `lib/testing.dart` re-exports its `src/` file by a relative path, and is the one
# file that may). So nothing in a release build refers to it.
DART_DIRECTIVE = re.compile(r"^\s*(import|export)\s")
# Every URI a directive names, not only the first: `import 'dart:async' if (dart.library.io)
# 'package:zen_store/testing.dart';` depends on its second one. Only those before the directive's
# `;`: what follows it on the line is a comment, which may well quote a URI.
DART_URI = re.compile(r"['\"]([^'\"]+)['\"]")


def _directive_uris(text: str) -> "list[str]":
    return DART_URI.findall(text.split(";", 1)[0])


DART_TESTING_LIBRARY = re.compile(r"^package:[a-z0-9_]+/testing\.dart$")
TESTING_FILE = "lib/testing.dart"
# JSDoc blocks mean a continuation line starting with `*` is comment too.
TS_COMMENT = re.compile(r"^\s*(//|/\*|\*)")


class StaleScope(Exception):
    """A scan pattern matched nothing — the gate cannot vouch for a tree it never read."""


@dataclass(frozen=True)
class Hit:
    path: str
    line: int
    text: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}:{self.text.strip()}"


def _read_lines(path: Path) -> "list[str]":
    # A file that is not valid UTF-8 is not Dart source; skipping it beats crashing the gate, and
    # `errors="replace"` keeps a stray byte from hiding the rest of an otherwise scannable file.
    return path.read_text(encoding="utf-8", errors="replace").splitlines()


def _sources(root: Path, scopes, patterns, exclude) -> "list[Path]":
    """Every source file under `scopes` matching `patterns`, minus `exclude`.

    Raises StaleScope if a scope pattern matches no directory — see the module docstring.
    """
    files: "list[Path]" = []
    for scope in scopes:
        dirs = [d for d in root.glob(scope) if d.is_dir()]
        if not dirs:
            raise StaleScope(f"scope '{scope}' matched no directory under {root}")
        for d in dirs:
            for pattern in patterns:
                files.extend(f for f in d.rglob(pattern) if f.is_file() and not exclude(f))
    return sorted(files)


def dart_sources(root: Path) -> "list[Path]":
    """Every Dart library source in scope, generated output excluded."""
    return _sources(
        root, DART_LIB_SCOPES, ("*.dart",), lambda f: GENERATED_DIR in f.as_posix()
    )


def ts_sources(root: Path) -> "list[Path]":
    """Every admin panel source in scope, generated output excluded."""
    return _sources(
        root, TS_SRC_SCOPES, ("*.ts", "*.tsx"), lambda f: f.name.endswith(GENERATED_TS_SUFFIX)
    )


def pubspecs(root: Path) -> "list[Path]":
    """Every Dart package manifest under the client and app trees."""
    found: "list[Path]" = []
    for name in PUBSPEC_ROOTS:
        tree = root / name
        if not tree.is_dir():
            raise StaleScope(f"tree '{name}/' does not exist under {root}")
        found.extend(p for p in tree.rglob("pubspec.yaml") if ".dart_tool" not in p.as_posix())
    if not found:
        raise StaleScope(f"no pubspec.yaml found under {PUBSPEC_ROOTS} in {root}")
    return sorted(found)


def ts_packages(root: Path) -> "list[Path]":
    """The admin scaffold's and each panel's package.json.

    Globbed rather than walked: `node_modules` is full of manifests that are somebody else's
    dependencies, and a recursive scan would report those as this repository's choices.
    """
    found: "list[Path]" = []
    for pattern in TS_PACKAGE_GLOBS:
        hits = [p for p in root.glob(pattern) if p.is_file()]
        if not hits:
            raise StaleScope(f"pattern '{pattern}' matched no package.json under {root}")
        found.extend(hits)
    return sorted(found)


def _scan(files: "list[Path]", root: Path, keep) -> "list[Hit]":
    hits: "list[Hit]" = []
    for f in files:
        rel = f.relative_to(root).as_posix()
        for n, text in enumerate(_read_lines(f), start=1):
            if keep(rel, text):
                hits.append(Hit(rel, n, text))
    return hits


def check_provider_sdk(root: Path) -> "list[Hit]":
    """A. No client, app, or admin package may depend on an identity-provider SDK."""
    dart = _scan(pubspecs(root), root, lambda rel, t: PROVIDER_SDK_DART.search(t) is not None)
    ts = _scan(ts_packages(root), root, lambda rel, t: PROVIDER_SDK_TS.search(t) is not None)
    return dart + ts


def check_provider_secret(root: Path) -> "list[Hit]":
    """B. No client or admin source may name a provider host or credential.

    The anon key is public by design, which is exactly why its absence is checked: shipping it
    looks harmless and is how a second door into the provider gets built.
    """
    hit = lambda rel, t: PROVIDER_SECRET.search(t) is not None  # noqa: E731
    return _scan(dart_sources(root), root, hit) + _scan(ts_sources(root), root, hit)


def check_absolute_url(root: Path) -> "list[Hit]":
    """C. No absolute URL literal in client or admin source, except the one compile-time base.

    Comments are exempt on both sides: `ZenClient(baseUrl: 'http://...')` in a doc block is
    documentation, not a call the product makes.
    """

    def keep_dart(rel: str, text: str) -> bool:
        if rel.endswith(DART_CONFIG_FILE) or DART_COMMENT.match(text):
            return False
        return ABSOLUTE_URL_DART.search(text) is not None

    def keep_ts(rel: str, text: str) -> bool:
        if rel.endswith(TS_CONFIG_SUFFIX) or TS_COMMENT.match(text):
            return False
        return ABSOLUTE_URL_TS.search(text) is not None

    return _scan(dart_sources(root), root, keep_dart) + _scan(ts_sources(root), root, keep_ts)


def _resolve_directive(uri: str, source: Path, libs: "dict[str, Path]") -> "Path | None":
    """The file an import or export names, or None for one that is not a Dart file in the repo.

    A `package:` URI resolves through the package's `lib/` (package names are directory names
    here, as everywhere in this repository); anything else is relative to the importing file.
    """
    if uri.startswith("package:"):
        name, _, rest = uri[len("package:"):].partition("/")
        lib_dir = libs.get(name)
        return (lib_dir / rest).resolve() if lib_dir is not None and rest else None
    if uri.startswith("dart:"):
        return None
    return (source.parent / uri).resolve()


def check_testing_library(root: Path) -> "list[Hit]":
    """D. No client or app library source may depend on test support.

    A `testing.dart` is test support (`ZenOfflineTransport`): tests import it. What this gate
    guarantees is that no `lib/` depends on it, so nothing in a release build refers to it. That
    the compilers would also drop an unused class is a separate fact, enforced by nothing here and
    not relied on. Nothing else would notice the day one library depended on it, so it is checked
    here:

    - an import or export of a `testing.dart` is a hit anywhere in `lib/`, however it is spelled
      (`package:<p>/testing.dart`, or `testing.dart` by a relative path);
    - so is an import or export of any file that some `lib/testing.dart` exports (`package:` URI
      or relative path). That is the likelier leak: `export 'src/zen_offline_transport.dart';`
      added to the package's main library puts the helper in its public API, and the set is
      derived from the `testing.dart` files rather than named here.

    A package's own `lib/testing.dart` is the one file that may export its helpers. Comments are
    exempt, as in check C. Every URI of a directive before its `;` counts, so the second branch of
    a conditional import is seen and a trailing comment is not. A directive split across lines is
    not recognised; `dart format` keeps one this short on a line, which is why that is a note and
    not a case.
    """
    sources = dart_sources(root)
    libs: "dict[str, Path]" = {}
    for scope in DART_LIB_SCOPES:
        for lib_dir in root.glob(scope):
            if lib_dir.is_dir():
                libs[lib_dir.parent.name] = lib_dir

    testing_files = [lib_dir / "testing.dart" for lib_dir in libs.values()]
    helpers: "set[Path]" = set()
    for testing in testing_files:
        if testing.is_file():
            for text in _read_lines(testing):
                m = DART_DIRECTIVE.match(text)
                if m and m.group(1) == "export":
                    for uri in _directive_uris(text):
                        target = _resolve_directive(uri, testing, libs)
                        if target is not None:
                            helpers.add(target)

    exporters = {t.resolve() for t in testing_files}

    def keep(text: str, source: Path) -> bool:
        if DART_DIRECTIVE.match(text) is None or source.resolve() in exporters:
            return False
        for uri in _directive_uris(text):
            if DART_TESTING_LIBRARY.match(uri):
                return True
            target = _resolve_directive(uri, source, libs)
            # A testing.dart named by a relative path is as much a dependency as the same file
            # named by its package URI, and so is anything it exports.
            if target in helpers or target in exporters:
                return True
        return False

    hits: "list[Hit]" = []
    for f in sources:
        rel = f.relative_to(root).as_posix()
        for n, text in enumerate(_read_lines(f), start=1):
            if keep(text, f):
                hits.append(Hit(rel, n, text))
    return hits


# What a failed check says to close with: the rule behind it, once per rule however many checks of
# that rule failed. A trailer about the identity provider means nothing to a test-support import,
# so each check names the one that describes it.
CLIENT_SERVER_TRAILER = (
    "The client/server boundary is broken. The jZen backend is the ONLY thing a client",
    "may call: it is where a session is minted, where the provider's credentials live,",
    "and where roles are resolved. See STANDARDS 'The client talks to one server'.",
)
TEST_SUPPORT_TRAILER = (
    "Library source depends on test support. A package's testing.dart is for tests only: no",
    "lib/ may import it or any file it exports, so that nothing in a build refers to it. Move",
    "the helper's use into a test. See STANDARDS 'Test support shared between packages'.",
)

CHECKS = (
    (check_provider_sdk,
     "a client package depends on an identity-provider SDK:",
     "no client or admin package depends on a provider SDK",
     CLIENT_SERVER_TRAILER),
    (check_provider_secret,
     "client code names a provider host or credential:",
     "no provider host or credential in client or admin code",
     CLIENT_SERVER_TRAILER),
    (check_absolute_url,
     "client code hard-codes an absolute URL (the base is zenApiUrl / config.ts):",
     "the only base URL in client and admin code is the compile-time one",
     CLIENT_SERVER_TRAILER),
    (check_testing_library,
     "library source depends on a package's test support (testing.dart, or a file it exports):",
     "no library source depends on a package's test support",
     TEST_SUPPORT_TRAILER),
)


def main(root: "Path | None" = None) -> int:
    root = root or lib.repo_root()
    print("Checking the client/server boundary...")

    trailers: "list[tuple[str, ...]]" = []
    for check, bad, good, trailer in CHECKS:
        try:
            hits = check(root)
        except StaleScope as e:
            # Not "no violations found" — "nothing was examined". Reported as a failure precisely
            # because the sh version reported it as a pass.
            lib.fail(f"the scan is stale and checked nothing: {e}")
            hits = None
        else:
            if hits:
                lib.fail(bad, [str(h) for h in hits])
            else:
                lib.ok(good)
        if (hits is None or hits) and trailer not in trailers:
            trailers.append(trailer)

    print()
    if not trailers:
        print("Boundary intact: the client talks to the jZen backend and nothing else.")
        return 0
    for trailer in trailers:
        for line in trailer:
            print(line)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
