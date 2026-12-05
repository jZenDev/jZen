#!/bin/sh
# Make the Maven wrapper download Maven now, and retry that download once if it fails.
#
# usage: mvnw-warm.sh <path to mvnw>
#
# The wrapper fetches the Maven distribution from repo.maven.apache.org on its first call, whichever
# task makes it. A network failure at that moment is not a fault in the change under test, so the
# call is made on its own (`mvnw --version` does the download and nothing else) and tried a second
# time. Only the download is retried: a build that fails is reported once, by the task that ran it.
#
# The first failure's output is kept in the log, the retry is announced, and a second failure exits
# non-zero. Nothing is swallowed. A warm wrapper answers `--version` in well under a second, so
# calling this ahead of every Maven task costs nothing worth avoiding.
# ZEN_MVN_RETRY_DELAY is the pause in seconds between the attempts (default 5).
set -eu

mvnw="${1:?usage: mvnw-warm.sh <path to mvnw>}"
first="$(mktemp)"
trap 'rm -f "$first"' EXIT

if "$mvnw" --version >"$first" 2>&1; then
  exit 0
fi

echo ">> Maven wrapper (mvnw --version) failed; first failure:"
sed 's/^/   | /' "$first"
echo ">> retrying the Maven wrapper once"
sleep "${ZEN_MVN_RETRY_DELAY:-5}"
if ! "$mvnw" --version; then
  echo ">> Maven wrapper (mvnw --version) failed again after one retry; giving up." >&2
  exit 1
fi
