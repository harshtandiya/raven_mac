#!/bin/bash
# Checks what is committed but not pushed, plus what is staged: exports the index to a folder of its own in .local/ and runs check.sh --live there.
# Usage: scripts/check-commit.sh
# Prints the id of the tree that passed. Never commits, never pushes.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { echo "check-commit: $*" >&2; exit 1; }
pushed="$(git rev-parse "@{upstream}")"
git diff --cached --quiet "$pushed" && die "nothing is staged or waiting to be pushed"
tree="$(git write-tree)"
private=(testserver.json alice.pw server.sh fixtures.json)
for file in "${private[@]}"; do [ -e ".local/$file" ] || die ".local/$file is missing"; done

# No key, secret or password of the test server may be in what gets committed. The field is named, never the value.
found="$(git diff --cached "$pushed" --text --no-color --no-ext-diff | /usr/bin/python3 -I -c '
import json, re, sys
added = b"\n".join(line for line in sys.stdin.buffer.read().split(b"\n") if line.startswith(b"+"))
def fields(value, path):
    if isinstance(value, dict):
        for key, inner in value.items():
            yield from fields(inner, f"{path}.{key}" if path else key)
    elif re.search("(key|secret|password|token)$", path, re.I):
        yield f"{path} in testserver.json", str(value)
secrets = list(fields(json.load(open(".local/testserver.json")), ""))
secrets += [("a line of alice.pw", line.strip()) for line in open(".local/alice.pw").read().splitlines()]
if not any(value for _, value in secrets):
    sys.exit("no secrets to look for")
print(", ".join(name for name, value in secrets if value and value.encode() in added))
')" || die "the search for secrets did not run"
[ -z "$found" ] || die "the staged changes hold $found"

# Documents are in no build and no check reads them.
if [ -z "$(git diff --cached --name-only --no-renames "$pushed" -- ':(exclude)*.md')" ]; then
  echo "only documents changed, the app is not checked"
  echo "passed: tree $tree"
  exit
fi

copy="$(mktemp -d "$PWD/.local/commit.XXXXXX")"
trap 'rm -rf "$copy"' EXIT
git archive "$tree" | tar -xf - -C "$copy"
mkdir -p "$copy/.local"
for file in "${private[@]}"; do ln -s "$PWD/.local/$file" "$copy/.local/$file"; done

passed=1
"$copy/scripts/check.sh" --live || passed=
rm -rf .local/logs/commit
mkdir -p .local/logs
cp -R "$copy/.local/logs" .local/logs/commit
[ -n "$passed" ] || die "tree $tree did not pass, logs in .local/logs/commit"
[ "$(git write-tree)" = "$tree" ] || die "the index changed during the check: what is staged now is not what passed"
echo "passed: tree $tree"
