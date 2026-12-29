#!/usr/bin/env python3
"""Keep secrets out of tool output.

Whatever a command prints is saved in the agent's transcript and sent to the model. A `sed` or `grep -v` that
masks the lines one thought of still shows the ones one did not, so this guard does not trust masking by hand.

  PreToolUse   refuses a command or a file tool that would show a secrets file, a signing or SSH key, a tool's
               saved login, the environment of a container, a process or the shell, a scheduler job's headers or
               a Secret Manager value; also `git add` of a secrets file and loading one under `set -x`. Loading a
               secrets file, copying it as a secrets file, testing that it exists and listing its key NAMES stay
               allowed.
  PostToolUse  the net below: replaces any secret value (from the local secrets file, or of a well-known shape)
               in the output with `[REDACTED ...]` before the model sees it. It does not run for a failed command.

It stops accidents, not an attacker: a program can always read a file this cannot see it reading.

By hand, to learn WHERE a secret leaked without showing it:

    python3 .claude/hooks/secret_guard.py scan PATH...      # prints file: KEY NAMES, never a value
"""

from __future__ import annotations

import fnmatch
import glob
import json
import os
import re
import shlex
import subprocess
import sys

# Files other than `.env` whose contents are a secret: signing keys and the saved logins of the tools the
# deploy tasks drive.
OTHER_SECRET_FILES = (r"key\.properties|[\w*-]*\.(?:jks|keystore|p12|p8)|\.netrc|application_default_credentials\.json|"
                      r"credentials\.db|access_tokens\.db|pub-credentials\.json|\.zsh_history|\.bash_history")
# Named only together with their directory: `hosts.yml` and `config.json` alone mean nothing.
SECRET_LOCATIONS = r"\.supabase/access-token|\.config/gh/hosts\.yml|\.docker/config\.json|\.m2/settings\.xml|\.config/gcloud(?:/[^'\"`\s]*)?"
# The same, matched without spaces, so that a sentence ending in such a path is not taken for the path.
# A project's own `.npmrc` is configuration; the one in the home directory holds the registry login.
SSH_PATH = re.compile(r"(?:\S*/)?\.ssh(?:/\S*)?")
HOME_LOGINS = (rf"{SSH_PATH.pattern}|(?:\S*/)?(?:\.aws/credentials|\.kube/config|\.pub-cache/credentials\.json)|"
               r"(?:~|\$\{?HOME\}?|/Users/[^/\s]+|/home/[^/\s]+|/root)/\.npmrc")
HOME_LOGIN = re.compile(HOME_LOGINS)

# `deploy/prod.env`, `*.env`; not `example.env`, nor `process.env` and `Platform.env`, which is how code names its
# environment, nor `!**/*.env`, which leaves the file out.
NAMED_ENV = re.compile(r"(?!!)(?:\S*/)?(?!(?:process|(?:import\.)?meta|example|sample|template)\.env)"
                       r"[a-z0-9_*?\[$][^/\s=:,()\\]*\.env")
# A whole word that is a path to a secrets file: `.env`, `x/.env.local`, `.envrc`, `prod.env`; not `.env.example`.
ENV_PATH = re.compile(rf"(?:(?:.*/)?\.env(?:rc)?(?!\.example)(?:[.*?\[{{][^/]*)?|{NAMED_ENV.pattern})")
SECRET_PATH = re.compile(rf"{ENV_PATH.pattern}|(?:.*/)?(?:{OTHER_SECRET_FILES})|.*(?:{SECRET_LOCATIONS})|{HOME_LOGINS}")
# The same inside program text: a quoted string that ends in the file's name.
ENV_IN_CODE = re.compile(r"""['"/]\.env(?:rc)?(?!\.example)(?:\.[\w-]+|\*)?['"`]""")
ENV_ANYWHERE = re.compile(r"(?<![\w.\\-])\.env(?:rc)?(?!\.example)(?![\w-])")
# `. ./.env` or `source prod.env`, also inside the quotes of `bash -c`.
LOADS_ENV = re.compile(r"""(?:^|[\s;&|('"])(?:\.|source)\s+['"]?[^\s;&|'"]*\.env(?:rc)?(?!\.example)(?![\w-])""")

# A program that prints its whole environment. Handing it to a child process (`env=dict(os.environ)`) prints nothing.
ENV_FOR_CHILD = re.compile(r"\benv\s{0,9}[=:]\s{0,9}(?:"
                           r"(?:dict\()?\{?\s{0,9}(?:\*\*|\.\.\.)?(?:os\.environ|process\.env)\b(?!\.(?:items|values))"
                           r"|\{[^{}]{0,300}\bos\.environ\.items\(\)[^{}]{0,300}\})")
# Not after `"X" in`, nor inside `len(...)` or a list of names; `'process.env'` in quotes is only text.
# The bounded gaps keep a long one-line script from taking seconds.
NOT_VALUES = r"(?<!\bin )(?<!\blen\()(?<!\bsorted\()(?<!\blist\()(?<!\bset\()(?<!\.keys\()(?<!['\"])"
ENV_DUMP = re.compile(
    rf"(?:print|pp|dumps?|write|log)\w{{0,20}}\([^;\n]{{0,300}}{NOT_VALUES}os\.environb?(?:\.copy\(\))?(?!\s*[\w.\[])"
    r"|(?:print|pp|dumps?|write|log)\w{0,20}\([^;\n]{0,300}os\.environb?\.(?:items|values)\("
    r"|os\.environb?\.(?:items|values)\([\s\S]{0,160}?\b(?:print|pp|dumps?|write|log)\w{0,20}\("
    rf"|(?:console\.\w+|stringify|entries|values|write|inspect)\([^;\n]{{0,300}}{NOT_VALUES}process\.env(?!\s*[\w.\[?])"
    r"|^\s*process\.env\s*;?\s*$"
    r"|\b(?:p|pp|puts|print)[\s(]+ENV\b(?!\s*(?:\[|\.(?:fetch|key|dig)))"
    r"|\bprint\b[^;\n]{0,300}%ENV\b")

SECRET_KEY = re.compile(r"SECRET|PASSWORD|TOKEN|PRIVATE|(?:^|_)KEY(?:$|_)", re.I)
# `${NAME:+set}` and `${#NAME}` print no value, so neither is matched.
SECRET_VAR = re.compile(r"\$\{?\w*(?:SECRET|PASSWORD|TOKEN|_KEY)\w*(?!\w|:?\+)", re.I)
# A secret piped straight into the command that stores it is never shown.
PIPED_SECRET = re.compile(r"\b(?:echo|printf)\b[^;&|\n]*\|(?=\s*(?:[A-Z_]+=\S+\s+)*"
                          r"(?:docker login|task zen:secrets:set|gcloud secrets (?:create|versions add))\b)")
# A login token caught in a variable is not printed; `GH_TOKEN="$(gh auth token ...)"` is how a PR is opened.
TOKEN_COMMAND = r"(?:gh auth token|gcloud auth print-(?:access|identity)-token)[^()|;&]*"
CAPTURED_TOKEN = re.compile(rf"""\b(\w+)=("?)\$\({TOKEN_COMMAND}(?:\|\|\s*{TOKEN_COMMAND})*\)\2""")
MIN_VALUE = 12  # shorter values ("postgres") are not secrets and would redact ordinary words

SHAPES = [
    ("Google OAuth secret", re.compile(r"GOCSPX-[\w-]{20,}")),
    ("GitHub token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_\w{40,})")),
    ("Supabase secret", re.compile(r"\b(?:sb_secret_[\w-]{20,}|sbp_[a-f0-9]{40})")),
    ("Brevo key", re.compile(r"\bx(?:keysib|smtpsib)-[a-f0-9]{40,}[\w-]*")),
    ("Google access token", re.compile(r"\bya29\.[\w-]{30,}")),
    ("authorization header", re.compile(r"(?i)(?<=authorization: bearer )[\w.~+/=-]{24,}|(?<=apikey: )[\w.~+/=-]{24,}")),
    ("private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----[A-Za-z0-9+/=\s\\]{40,}")),
]

HARMLESS = {"test", "[", "[[", "ls", "stat", "rm", "touch", "chmod", "du", "wc", "cd", "realpath", "basename",
            "dirname", "readlink", "file", "mkdir"}
INTERPRETERS = re.compile(r"^(python[\d.]*|node|ruby|perl|php|awk|deno|bun|tsx|ts-node|jshell)$")
SHELLS = {"sh", "bash", "zsh", "dash", "eval"}
PREFIXES = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time", "command", "exec", "sudo",
            "nohup", "env", "xargs"}
SEPARATORS = set(";&|()\n")
# Commands that hand a list of file names to the command after them.
FAN_OUT = {"xargs", "parallel"}
# Commands that print what is in the files they are given.
READERS = {"cat", "head", "tail", "grep", "sed", "awk", "less", "more", "bat", "nl", "tac", "od", "xxd", "strings",
           "base64", "sort", "cut"}
# Commands whose first argument is a pattern or a program, not a file.
PATTERN_FIRST = {"grep", "egrep", "fgrep", "rg", "sed", "awk"}
# Commands whose arguments the shell expands to file names. Elsewhere `.*` is mostly a regular expression.
GLOB_COMMANDS = READERS | PATTERN_FIRST | {"diff", "for", "find", "ls"}
# Flags followed by a value that is neither the pattern nor a file. Per tool: `-v` takes one in awk, not in grep.
# In `-tdart` the value is attached, so nothing may stand between the dash and the flag but flags without a value.
GREP_VALUE_FLAGS = re.compile(r"-[^\WABCmdD]*[ABCmdD]|--(?:include|exclude|exclude-dir|max-count|context)")
VALUE_FLAGS = {"grep": GREP_VALUE_FLAGS, "egrep": GREP_VALUE_FLAGS, "fgrep": GREP_VALUE_FLAGS,
               "rg": re.compile(r"-[^\WABCmgtTjMrEd]*[ABCmgtTjMrEd]|--(?:glob|type|type-not|max-count|context)"),
               "awk": re.compile(r"-[Fv]")}
# Tools that use a saved login or a key named on their command line and do not show it.
LOGIN_USERS = {"ssh", "ssh-add", "ssh-keygen", "scp", "kubectl", "npm", "pnpm", "export"}
# `flutter run --dart-define-from-file=dev.env`, `node --env-file=dev.env`: loaded, not shown.
LOADING_FLAG = re.compile(r"--(?:env-file|dart-define-from-file)")
# `-d @file`, `-F name=@file`, `-F 'name=<file;type=x'`: curl sends the file, and the answer may show it.
CURL_UPLOAD = re.compile(r"(?:-[A-Za-z]|--[\w-]+=)?(?:[\w.-]+=?)?[@<]([^;]+)(?:;.*)?")
# `git show REF:path` prints a committed file, and the file is named after a colon.
COMMITTED_ENV = re.compile(rf"[^:/\s]*:{ENV_PATH.pattern}")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_]\w*)\1")


# ---------------------------------------------------------------------------------------------------------------
# shell text
# ---------------------------------------------------------------------------------------------------------------

def split_heredocs(command: str) -> tuple[str, list[tuple[str, str]]]:
    """The command without heredoc bodies, and (the line that opened it, body) for each."""
    out, bodies = [], []
    lines = command.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        i += 1
        for m in HEREDOC.finditer(line):
            body = []
            while i < len(lines) and lines[i].strip() != m.group(2):
                body.append(lines[i])
                i += 1
            i += 1
            bodies.append((line, "\n".join(body)))
    return "\n".join(out), bodies


def segments(text: str) -> list[list[str]]:
    """Simple commands, as word lists. `<`, `>` and `>>` stay as words of their own. ValueError on unclosed quotes."""
    text = re.sub(r"\\\n", " ", text)
    text = re.sub(r"(?m)^\s*#.*$", "", text)
    # `find . \( -name x \)` and `-exec ... \;`: an escaped one is an argument, not the end of the command
    text = re.sub(r"(?<!\\)\\([();])", "_", text)
    # the `2` of `2>file` is part of the redirection; `cp x 2 >file` copies to a file named 2
    text = re.sub(r"(?<![^\s;&|()])\d+(?=[<>])", "", text)
    lexer = shlex.shlex(text, posix=True, punctuation_chars=";&|()<>\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    result: list[list[str]] = [[]]
    for word in lexer:
        if word and set(word) <= SEPARATORS:
            result.append([])
        else:
            result[-1].append(word)
    return [s for s in result if s]


def strip_prefixes(words: list[str]) -> list[str]:
    """The command proper: without `if`, `env`, `NAME=value` and the like in front of it."""
    i = 0
    while i < len(words) - 1 and (words[i] in PREFIXES or re.match(r"^\w+=", words[i])) \
            and not words[i + 1].startswith((">", "&>")):
        i += 1
    return words[i:]


def substitutions(word: str) -> list[str]:
    return [word[word.index("$(") + 2:word.rindex(")")]] if "$(" in word and ")" in word else []


def is_env(word: str) -> bool:
    if word.startswith("--exclude"):
        return False
    if SECRET_PATH.fullmatch(word):
        return True
    return "=" in word and bool(SECRET_PATH.fullmatch(word.split("=", 1)[1]))


def braces(word: str) -> list[str]:
    """`{a,b}.md` as the shell expands it."""
    m = re.search(r"\{([^{}]*,[^{}]*)\}", word)
    if not m:
        return [word]
    return [done for part in m.group(1).split(",") for done in braces(word[:m.start()] + part + word[m.end():])]


def glob_names_env(word: str) -> bool:
    """A glob that expands to a secrets file without spelling its name: `.e*`, `.*`, `{.env,x}`.

    A bare `*` does not: neither the shell nor a search takes it to mean hidden files.
    """
    if not re.search(r"[*?\[{]", word) or re.search(r"\s", word) or word.startswith(("!", "-")):
        return False
    for path in braces(word):
        name = path.rsplit("/", 1)[-1].replace("[^", "[!")
        if ("{" in word and SECRET_PATH.fullmatch(path)) or \
                (name.startswith(".") and any(fnmatch.fnmatchcase(t, name) for t in (".env", ".env.local", ".envrc"))):
            return True
    return False


def pattern_index(core: list[str]) -> int | None:
    """Where the pattern of a `grep` or the program of a `sed` stands, when it is an argument of its own."""
    name = os.path.basename(core[0])
    if name not in PATTERN_FIRST:
        return None
    for i, word in enumerate(core[1:], 1):
        if re.match(r"-[A-Za-z]*[ef]$|--(?:regexp|file|expression)", word):
            return i + 1 if re.fullmatch(r"-[A-Za-z]*e|--regexp|--expression", word) else None
    for i, word in enumerate(core[1:], 1):
        if not word.startswith("-") and not (name in VALUE_FLAGS and VALUE_FLAGS[name].fullmatch(core[i - 1])):
            return i
    return None


def resolve_operands(words: list[str]) -> list[str]:
    """The same command with every other spelling of a secrets file replaced by its path.

    The checks below compare whole words with the file's name. Here `.e*` and curl's `@.env` become that name, and a
    search pattern that only looks like a file (`grep Platform.env lib`) stops looking like one.
    """
    core = strip_prefixes(words)
    start, name = len(words) - len(core), os.path.basename(core[0])
    pattern = pattern_index(core)
    globs = name in GLOB_COMMANDS or (name == "git" and "add" in core)
    out = list(words)
    for i, word in enumerate(words):
        at = i - start
        before = words[i - 1] if i else ""
        if before in ("<", "<>"):
            if glob_names_env(word):
                out[i] = ".env"
        elif at < 1:
            continue
        elif at == pattern:
            if NAMED_ENV.fullmatch(word):
                out[i] = "PATTERN"
        elif name == "curl":
            m = CURL_UPLOAD.fullmatch(word)
            if m and (SECRET_PATH.fullmatch(m.group(1)) or glob_names_env(m.group(1))):
                out[i] = ".env"
        elif globs and glob_names_env(word) and before not in ("--exclude", "--exclude-dir", "--include", "--ignore", "-I", "-x"):
            # `find . -not -path '*/.*'` and `-path '*/.*' -prune` leave the hidden files out
            if not (name == "find" and ("-prune" in core or words[i - 2] in ("-not", "!"))):
                out[i] = ".env"
    return out


def simple_commands(text: str) -> list[list[str]]:
    return [resolve_operands(words) for words in segments(text)]


# ---------------------------------------------------------------------------------------------------------------
# what is refused
# ---------------------------------------------------------------------------------------------------------------

def env_files(cwd: str) -> list[str]:
    """Every `.env` file this checkout can reach: its own and the main checkout's, at the root and per app."""
    roots = {os.path.realpath(cwd)}
    if os.environ.get("CLAUDE_PROJECT_DIR"):
        roots.add(os.path.realpath(os.environ["CLAUDE_PROJECT_DIR"]))
    for root in list(roots):
        try:
            out = subprocess.run(["git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir",
                                  "--show-toplevel"], capture_output=True, text=True, timeout=5).stdout.split("\n")
        except (OSError, subprocess.SubprocessError):
            continue
        if out[0]:
            roots.add(os.path.realpath(os.path.dirname(out[0])))
        if len(out) > 1 and out[1]:
            roots.add(os.path.realpath(out[1]))
    found: set[str] = set()
    for root in roots:
        for pattern in (".env*", "*.env", "apps/*/*/.env*", "apps/*/*/*.env"):
            found.update(glob.glob(os.path.join(glob.escape(root), pattern)))
    return sorted(p for p in found if os.path.isfile(p) and ENV_PATH.fullmatch(p))


def search_filters(args: list[str], rg: bool) -> tuple[list[str], list[str], list[str]]:
    """(globs that restrict the search, globs that leave files out, the other arguments)."""
    include, exclude, rest = [], [], []
    words = iter(args)
    for word in words:
        flag, eq, value = word.partition("=")
        if rg and flag in ("-t", "-T", "--type", "--type-not", "--type-add"):
            if not eq:
                next(words, "")  # its value is neither a pattern nor a path
            continue
        if flag in ("--include", "--exclude", "--exclude-dir", "--glob") or (rg and word == "-g"):
            value = value if eq else next(words, "")
            if flag == "--exclude-dir":
                continue
            if flag == "--exclude" or value.startswith("!"):
                exclude.append(value.lstrip("!"))
            else:
                include.append(value)
        else:
            rest.append(word)
    return include, exclude, rest


def recursive_search_hits_env(words: list[str], cwd: str) -> bool:
    name = os.path.basename(words[0])
    include, exclude, rest = search_filters(words[1:], name == "rg")
    flags = [w for w in rest if w.startswith("-")]
    short = "".join(f[1:] for f in flags if not f.startswith("--"))
    if name in ("grep", "egrep", "fgrep", "ugrep"):
        if not re.search(r"[rR]", short) and "--recursive" not in flags:
            return False
    elif name == "rg":
        # it reaches `.env` only with ignore files off (the file is git-ignored) and hidden files on
        unignored = "u" in short or any(f.startswith(("--no-ignore", "--unrestricted")) for f in flags)
        hidden = short.count("u") >= 2 or "." in short or "--hidden" in flags or flags.count("--unrestricted") >= 2
        if not (unignored and hidden) and "--no-ignore" not in flags:
            return False
    else:
        return False
    if re.search(r"[qlc]", short) or any(f.startswith(("--files", "--quiet", "--count")) for f in flags):
        return False
    reached = [f for f in env_files(cwd)
               if (not include or any(fnmatch.fnmatch(os.path.basename(f), g) for g in include))
               and not any(fnmatch.fnmatch(os.path.basename(f), g) for g in exclude)]
    paths = [w for w in rest if not w.startswith("-")][1:] or ["."]
    for p in paths:
        base = os.path.realpath(os.path.join(cwd, os.path.expanduser(p)))
        if any(f.startswith(base.rstrip("/") + "/") for f in reached):
            return True
    return False


def env_use_allowed(words: list[str]) -> bool:
    """May this simple command, which names a secrets file, run? Only if its output cannot hold a value."""
    if any(w in ("<", "<>") and is_env(words[i + 1]) for i, w in enumerate(words[:-1])):
        return False
    # a secrets file that is only written to is not read
    # ... and neither a redirection nor its `2` is an argument: `cp .env wt/.env 2>/dev/null` copies to wt/.env
    out = (">", ">>", ">|", "&>", ">&")
    read = [w for i, w in enumerate(words) if w not in out and not (i and words[i - 1] in out)]
    # `grep --exclude '.env*'` names the file in order to leave it out
    read = [w for i, w in enumerate(read) if not (i and read[i - 1] == "--exclude")]
    if not any(is_env(w) for w in read):
        return True
    read = strip_prefixes(read)
    name, args = os.path.basename(read[0]), read[1:]
    short = "".join(a[1:] for a in args if re.match(r"^-[A-Za-z]+$", a))
    if name in HARMLESS or read[0] in (".", "source") or name in ("echo", "printf"):
        return True
    if name in ("cp", "mv", "ln", "install"):
        dest = args[-1] if args else ""
        return is_env(dest) or dest == "." or dest.endswith("/")
    if name == "git":
        # not `add`: a staged secret is shown by the next `git diff --cached` and published by the next push
        if args[:1] == ["rm"] or args[:1] == ["restore"]:  # how a staged one is taken back out
            return bool({"--cached", "--staged"} & set(args)) and not {"-p", "--patch"} & set(args)
        if args[:1] == ["reset"]:
            return not {"-p", "--patch"} & set(args)  # `-p` shows the lines it asks about
        return bool(args) and args[0] in ("check-ignore", "ls-files", "status")
    if name in LOGIN_USERS:
        # `ssh -i KEY` uses the key; `ssh host cat .env` shows a file and `scp KEY host:` sends the key away
        return all(HOME_LOGIN.fullmatch(w.split("=", 1)[-1]) and (name != "scp" or args[i - 1] == "-i")
                   for i, w in enumerate(args) if is_env(w))
    if name in ("flutter", "dart", "node", "bun", "deno"):
        # code given on the command line or on stdin can print what the same command has just loaded
        if any(re.match(r"-[a-z]*[ep][a-z]*$|--(?:eval|print)\b|eval$|<<|-$", a) for a in args):
            return False
        return all(LOADING_FLAG.fullmatch(w.split("=", 1)[0]) or (i and LOADING_FLAG.fullmatch(args[i - 1]))
                   for i, w in enumerate(args) if is_env(w))
    if name == "rg":
        return "--files" in args or bool(re.search(r"[qcl]", short))
    if name in ("grep", "egrep", "fgrep"):
        return bool(re.search(r"[qcl]", short)) or "--quiet" in args
    if name == "cut":
        return "--complement" not in args and "-f1" in args and ("-d=" in args or ("-d" in args and "=" in args))
    if name == "find":
        return not any(a.startswith(("-exec", "-ok")) for a in args)
    if name == "sed":
        return bool(args) and args[0].startswith("-i") and not any("/dev/" in a for a in args)
    if name in ("docker", "supabase"):
        uses = [i for i, a in enumerate(args) if is_env(a)]
        return "config" not in args and all(args[i].startswith("--env-file=") or (i and args[i - 1] == "--env-file")
                                            for i in uses)
    return False


def other_source(words: list[str]) -> str | None:
    """Places other than the secrets file that print secrets."""
    text = " ".join(words)
    name = os.path.basename(words[0])
    if name == "gcloud" and "secrets versions access" in text:
        return "it prints a Secret Manager value"
    if name == "gcloud" and re.search(r"auth (?:application-default )?print-(?:access|identity)-token|config-helper", text):
        return "it prints a login token (capture it: TOKEN=$(...))"
    if name == "gcloud" and re.search(r"\bscheduler jobs (?:describe|list)\b", text):
        fmt = re.search(r"--format[= ](.*)", text)
        # the job sends its token in a header, so only named fields without `headers` or all of `httpTarget` will do
        if not fmt or not re.search(r"\(\s*\w", fmt.group(1)) or re.search(r"headers|httpTarget(?!\.\w)", fmt.group(1), re.I):
            return "a scheduler job's description holds the token it sends " \
                   "(name the fields: --format='value(httpTarget.uri,schedule)')"
    if (name == "task" and re.search(r"(?:^|\s)zen:secrets:get\b", text)) or \
            ((INTERPRETERS.match(name) or name == "zen-secrets.py") and re.search(r"zen-secrets\.py\b.*\sget\b", text)):
        return "it prints a production secret"
    if name == "gh" and (words[1:3] == ["auth", "token"] or
                         (words[1:3] == ["auth", "status"] and re.search(r"\s(?:-t|--show-token)\b", text))):
        return "it prints the GitHub token (capture it: GH_TOKEN=$(gh auth token ...))"
    if name == "supabase" and re.search(r"\bprojects api-keys\b|\bsecrets list\b", text):
        return "it prints a Supabase project's keys"
    if name == "git" and words[1:3] == ["credential", "fill"]:
        return "it prints the saved GitHub login"
    why = environment_problem(words)
    if why:
        return why
    if name == "security" and re.search(r"find-(?:generic|internet)-password\b.*\s-[wg]\b", text):
        return "it prints a Keychain password"
    if name == "security" and re.search(r"dump-keychain\b.*\s-\w*d", text):
        return "it prints Keychain passwords"
    if name == "curl":
        loud = any(re.match(r"^-[a-zA-Z]*v[a-zA-Z]*$|^--(?:verbose|trace)", w) for w in words[1:])
        if loud and re.search(r"authorization|api-?key|\$\{?\w*(?:KEY|TOKEN|SECRET|AUTH)|\s(?:-u|--user|-K|--config)\s", text, re.I):
            return "curl -v prints the request headers, the key among them (use -sS, or -D - for the answer's headers)"
    if name == "docker":
        if "inspect" in words[1:3]:
            fmt = re.search(r"(?:--format|-f)[= ](.*)", text)
            if not fmt or re.search(r"Env\b|json \.\s*\}|json \.Config\s*\}", fmt.group(1)):
                return "a container's description holds its environment (use --format with the one field you need)"
        # `run` too: a container started with --env-file holds the file's values
        if {"exec", "run"} & set(words[1:5]) and (
                any(os.path.basename(w) in ("env", "printenv") or (" " in w and re.search(r"\b(?:env|printenv)\b", w))
                    for w in words[2:]) or re.search(r"/proc/\w+/environ", text)):
            return "it prints a container's environment"
        if re.search(r"(?:^|\s)(?:-v|--volume|--mount)[= ]?\S*(?<![\w-])\.env(?!\.example)(?![\w-])", text):
            return "it mounts the secrets file into a container"
        if "exec" in words[1:3] and "/work/config" in text:
            return "it reads the secrets mounted into the container"
        if "compose" in words[1:2] and "config" in words:
            return "it prints the resolved environment"
    return None


def environment_problem(words: list[str]) -> str | None:
    """A dump of the shell's environment: the operator's deploy tokens are exported there."""
    name, args = os.path.basename(words[0]), words[1:]
    named = [a for i, a in enumerate(args) if not a.startswith(("-", ">", "<", "&>"))
             and not (i and args[i - 1].startswith((">", "&>")))]
    # `env 2>/dev/null` is still a bare `env`
    bare = words[:next((i for i, w in enumerate(words) if w.startswith(">") or w == "&>"), len(words))]
    if (bare in (["env"], ["env", "-0"])) or (name == "printenv" and not named) \
            or (name in ("export", "declare", "typeset") and not named) or bare == ["set"]:
        return "it prints the whole environment (ask for one variable: printenv ZEN_ENV)"
    if name == "printenv" and any(SECRET_KEY.search(a) for a in named):
        return "it prints a secret variable"
    if name in ("echo", "printf") and any(SECRET_VAR.search(a) for a in args):
        return "it prints a secret variable (test it with: echo \"${NAME:+set}\")"
    if name == "ps" and ps_shows_environment(args):
        return "it prints the environment of every process it lists (leave out `e` and `-E`)"
    if INTERPRETERS.match(name) and any(dumps_environment(a) for a in args):
        return "a script in it prints the whole environment (print the one variable you need)"
    return None


def dumps_environment(code: str) -> bool:
    return bool(ENV_DUMP.search(ENV_FOR_CHILD.sub("", code)))


def ps_shows_environment(args: list[str]) -> bool:
    """`ps eww` and `ps -E` do; `ps -e` only lists every process, and `-o etime` names a column."""
    value_next = False
    for arg in args:
        if arg.startswith((">", "<", "&>")):
            break
        options = None if value_next else re.fullmatch(r"(-?)([A-Za-z]+)", arg)
        value_next = False
        if options:
            flags = re.split(r"[oO]", options.group(2))[0]
            if "E" in flags or ("e" in flags and not options.group(1)):
                return True
            value_next = options.group(2)[-1] in "oOpuUtgGC"
    return False


def traces(parts: list[list[str]]) -> bool:
    """`set -x` or `bash -x`: the shell then prints every line it runs, those of a loaded file included."""
    for words in parts:
        core = strip_prefixes(words)
        if os.path.basename(core[0]) in SHELLS | {"set"}:
            for i, word in enumerate(core[1:], 1):
                if not word.startswith(("-", "+")) and not re.fullmatch(r"[-+][A-Za-z]*o", core[i - 1]):
                    break
                if re.fullmatch(r"-[A-Za-z]*x[A-Za-z]*", word) or (word == "xtrace" and core[i - 1].startswith("-")):
                    return True
    return False


def fanned_out(words: list[str]) -> set[str]:
    """The names of everything on an `xargs` or `parallel` command line; empty when neither is the command.

    All of them, not the first one: `env`, `timeout 5` or a flag's value can stand before the command that reads.
    """
    for i, word in enumerate(words):
        if os.path.basename(word) in FAN_OUT:
            return {os.path.basename(w) for w in words[i + 1:]}
        # anywhere else it is only an argument, as in `grep -n parallel Taskfile.yml`
        if not (word in PREFIXES or re.match(r"^\w+=", word)):
            break
    return set()


def lists_env(core: list[str]) -> bool:
    """A `find` or `ls` whose output holds the secrets file's name; not one that leaves it out."""
    if os.path.basename(core[0]) not in ("find", "ls") or "-prune" in core:
        return False
    for i, word in enumerate(core):
        if not (i and is_env(word)) or core[i - 1] in ("-I", "--ignore"):
            continue
        # `find` leaves it out with `-not -name .env`, so the negation stands two words back
        if i > 1 and core[i - 1] in ("-name", "-iname", "-path", "-ipath") and core[i - 2] in ("-not", "!"):
            continue
        return True
    return False


def reads_listed_env(parts: list[list[str]]) -> bool:
    """A reader is handed what a listing of the secrets file found: by a substitution or a loop variable."""
    cores = [strip_prefixes(words) for words in parts]
    listed: set[str] = set()  # loop variables that hold the listed names
    for i, core in enumerate(cores):
        name = os.path.basename(core[0])
        following = i + 1 < len(cores) and lists_env(cores[i + 1])
        if core[0] == "for" and len(core) > 2 and core[-1] == "$" and following:
            listed.add(core[1])
        elif name == "read" and any(lists_env(c) for c in cores[:i]):
            listed.update(a for a in core[1:] if not a.startswith("-"))
        elif name in READERS:
            if core[-1] == "$" and following:
                return True
            for word in core[1:]:
                if any(re.search(rf"\$\{{?{re.escape(var)}(?!\w)", word) for var in listed):
                    return True
                # a quoted `"$(ls .env)"` is one word, so what it runs has to be taken out of it
                for inner in substitutions(word):
                    try:
                        if any(lists_env(strip_prefixes(nested)) for nested in simple_commands(inner)):
                            return True
                    except ValueError:
                        pass  # command_problem refuses an unparseable command that names the file
    return False


def command_problem(command: str, cwd: str, depth: int = 0) -> str | None:
    """Why this command must not run, or None."""
    if depth > 3:
        return "it names the secrets file and is nested too deep to check" if ENV_ANYWHERE.search(command) else None
    command = CAPTURED_TOKEN.sub(r"\1=captured", PIPED_SECRET.sub("true |", command))
    text, bodies = split_heredocs(command)
    for opener, body in bodies:
        consumer = re.split(r"[|;&(]", opener.split("<<")[0])[-1].split()
        name = os.path.basename(strip_prefixes(consumer)[0]) if consumer else ""
        if INTERPRETERS.match(name) and ENV_IN_CODE.search(body):
            return "a script in it reads the secrets file"
        if INTERPRETERS.match(name) and dumps_environment(body):
            return "a script in it prints the whole environment (print the one variable you need)"
        if name in SHELLS:
            problem = command_problem(body, cwd, depth + 1)
            if problem:
                return problem
    # outside single quotes, backticks run what they hold; the tokenizer would split them at the spaces
    # an escaped backtick is text, as in a PR description in double quotes
    for inner in re.findall(r"`([^`]+)`", re.sub(r"'[^']*'", "''", re.sub(r"(?<!\\)((?:\\\\)*)\\`", r"\1_", text))):
        problem = command_problem(inner, cwd, depth + 1)
        if problem:
            return problem
    try:
        parts = simple_commands(text)
    except ValueError:
        return "it names the secrets file and cannot be parsed" if ENV_ANYWHERE.search(text) else None
    if LOADS_ENV.search(command) and traces(parts):
        return "tracing (`-x`) prints every value the secrets file sets (load it without tracing)"
    if reads_listed_env(parts):
        return "it can print values of the secrets file"

    for words in parts:
        core = strip_prefixes(words)
        name = os.path.basename(core[0])
        nested = [inner for word in words for inner in substitutions(word)]
        if name == "eval":
            nested.append(" ".join(core[1:]))
        elif name in SHELLS:
            nested += [word for word in core[1:] if " " in word]
            # `zsh -ic env`: what follows -c runs, one word or not
            nested += [core[i + 1] for i, word in enumerate(core[:-1]) if re.match(r"^-[a-z]*c$", word)]
        for inner in nested:
            problem = command_problem(inner, cwd, depth + 1)
            if problem:
                return problem
        # `find -name .env | xargs cat`: the file is named elsewhere on the line, xargs hands it to the reader
        fed = fanned_out(words)
        # These also read what they are handed when the name arrives some other way (`grep .env | xargs cat`);
        # for the rest, a listing has to name the file, or `. ./.env; ... | xargs kill` would be refused.
        if (fed & {"cat", "head", "tail", "grep", "sed", "awk"} and ENV_ANYWHERE.search(text)) or \
                (fed & (READERS | SHELLS) and any(lists_env(strip_prefixes(p)) for p in parts)):
            return "it can print values of the secrets file"
        # `-e`, `-t` and `-s` print no content for `cat-file`; `git show -s` on a file still prints it
        if name == "git" and any(w in ("show", "cat-file") for w in core[1:]) \
                and not ("cat-file" in core and any(w in ("-e", "-t", "-s") for w in core[1:])) \
                and any(COMMITTED_ENV.fullmatch(w) for w in core[1:]):
            return "it prints a committed secrets file"
        if name == "cd" and len(core) > 1:
            cwd = os.path.join(cwd, os.path.expanduser(core[1]))
        if INTERPRETERS.match(name) and any(ENV_IN_CODE.search(w) for w in core[1:]):
            return "a script in it reads the secrets file"
        why = other_source(core)
        if why:
            return why
        if recursive_search_hits_env(core, cwd):
            return "a recursive search here also prints lines of the secrets file " \
                   "(add --exclude='.env*' --exclude='*.env')"
        if any(is_env(w) for w in words) and not env_use_allowed(words):
            return "it can print values of the secrets file"
    return None


def path_problem(tool_input: dict) -> str | None:
    paths = [tool_input.get(k) for k in ("file_path", "notebook_path", "path", "glob")]
    paths += tool_input.get("files") or []
    if any(isinstance(p, str) and SECRET_PATH.fullmatch(p) for p in paths):
        return "the tool's answer shows the file's contents"
    # Grep takes several globs in one string
    if any(glob_names_env(g) for g in str(tool_input.get("glob") or "").split()):
        return "the search also prints lines of the secrets file"
    return None


# ---------------------------------------------------------------------------------------------------------------
# values
# ---------------------------------------------------------------------------------------------------------------

def secret_values(cwd: str) -> dict[str, str]:
    """value -> key name, for the keys of the local secrets files whose name says they are secret."""
    values: dict[str, str] = {}
    for path in env_files(cwd):
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    m = re.match(r"\s*(?:export\s+)?(\w+)\s*=\s*(.*?)\s*$", line)
                    if m and SECRET_KEY.search(m.group(1)):
                        value = m.group(2).strip("\"'")
                        if len(value) >= MIN_VALUE:
                            values[value] = m.group(1)
        except OSError:
            continue
    return values


def environment_values() -> dict[str, str]:
    """The same, for secrets the operator exported into the shell."""
    return {v: k for k, v in os.environ.items()
            if SECRET_KEY.search(k) and len(v) >= MIN_VALUE and not v.startswith("/")}


def redact(obj, values: dict[str, str], hits: set[str]):
    if isinstance(obj, str):
        for value in sorted(values, key=len, reverse=True):
            if value in obj:
                hits.add(values[value])
                obj = obj.replace(value, f"[REDACTED {values[value]}]")
        for label, shape in SHAPES:
            if shape.search(obj):
                hits.add(label)
                obj = shape.sub(f"[REDACTED {label}]", obj)
        return obj
    if isinstance(obj, list):
        return [redact(x, values, hits) for x in obj]
    if isinstance(obj, dict):
        return {k: redact(v, values, hits) for k, v in obj.items()}
    return obj


# ---------------------------------------------------------------------------------------------------------------
# entry points
# ---------------------------------------------------------------------------------------------------------------

def refuse(why: str) -> int:
    print("Blocked by the secret guard (.claude/hooks/secret_guard.py): " + why + ".\n\n"
          "Whatever a command prints is saved and sent to the model, so secrets must never be printed, not even\n"
          "with some lines masked. Do not work around this. What is allowed:\n"
          "  - load it:           set -a; . ./.env; set +a; <a command that does not print it>\n"
          "  - is a variable set: echo \"${NAME:+set}\"\n"
          "  - has one leaked:    python3 .claude/hooks/secret_guard.py scan PATH...\n"
          "Key names, a test for a key and a copy of `.env` are refused by permissions.deny in Claude Code: ask the\n"
          "owner. The same if the task really needs a value.", file=sys.stderr)
    return 2


def scan(paths: list[str]) -> int:
    values = {v.encode(): k for v, k in secret_values(os.getcwd()).items()}
    if not values:
        print("no secrets file found, nothing to look for", file=sys.stderr)
        return 1
    found = 0
    for start in paths:
        tree = os.walk(start) if os.path.isdir(start) else [(os.path.dirname(start), [], [os.path.basename(start)])]
        for folder, _, names in tree:
            for name in names:
                path = os.path.join(folder, name)
                if ENV_PATH.fullmatch(name) or not os.path.isfile(path) or os.path.islink(path):
                    continue
                try:
                    with open(path, "rb") as fh:
                        data = fh.read()
                except OSError:
                    continue
                hit = sorted(k for v, k in values.items() if v in data)
                if hit:
                    found += 1
                    print(f"{path}: {', '.join(hit)}")
    print(f"{found} file(s) hold a secret", file=sys.stderr)
    return 0


def main() -> int:
    if len(sys.argv) > 2 and sys.argv[1] == "scan":
        return scan(sys.argv[2:])
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        return 0
    event = payload.get("hook_event_name")
    tool_input = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()

    if event == "PreToolUse":
        try:
            command = tool_input.get("command")
            why = command_problem(command, cwd) if isinstance(command, str) else path_problem(tool_input)
        except Exception as exc:  # a bug here must not open the door it guards
            why = f"the guard failed ({type(exc).__name__}) on a call that names the secrets file" \
                if ENV_ANYWHERE.search(raw) else None
        return refuse(why) if why else 0

    if event == "PostToolUse":
        hits: set[str] = set()
        clean = redact(payload.get("tool_response"), {**environment_values(), **secret_values(cwd)}, hits)
        if hits:
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "PostToolUse",
                "updatedToolOutput": clean,
                "additionalContext": f"The secret guard removed a secret ({', '.join(sorted(hits))}) from this "
                                     "output. Do not try to read it again. Tell the owner in your next message which "
                                     "secret it was and which command showed it.",
            }}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
