#!/bin/bash
# A working copy of its own for one builder.
# Usage: scripts/lane.sh <name>            a worktree in .local/lanes/<name> on a new branch <name> from HEAD
#        scripts/lane.sh --remove <name>   removes it and its branch, only if nothing in it would be lost
set -euo pipefail
cd "$(dirname "$0")/.."
# Lanes live under the main checkout, also when this runs in a lane.
root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
die() { echo "lane: $*" >&2; exit 1; }

remove=
[ "${1:-}" = --remove ] && { remove=1; shift; }
name="${1:-}"
[[ $# = 1 && $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "usage: scripts/lane.sh [--remove] <name>"
lane="$root/.local/lanes/$name"

if [ -z "$remove" ]; then
  git worktree add -q -b "$name" "$lane" HEAD
  # Only these, and as links: logs, pictures and builds stay apart.
  mkdir -p "$lane/.local"
  for file in testserver.json alice.pw server.sh fixtures.json; do ln -s "$root/.local/$file" "$lane/.local/$file"; done
  echo "$lane"
  exit
fi

[ -d "$lane" ] || die "there is no lane at $lane"
unsaved="$(git -C "$lane" status --porcelain)"
[ -z "$unsaved" ] || die "kept, $name has changes that are not committed:"$'\n'"$unsaved"
kept=()
for branch in two-tier main; do
  git show-ref -q --verify "refs/heads/$branch" && kept+=("$branch")
done
refs=(HEAD) # and its own branch, should the lane have another one checked out
git show-ref -q --verify "refs/heads/$name" && refs+=("refs/heads/$name")
missing="$(git -C "$lane" log --oneline "${refs[@]}" --not "${kept[@]}")"
[ -z "$missing" ] || die "kept, $name has commits that are not in ${kept[*]}:"$'\n'"$missing"
git worktree remove "$lane"
git -C "$root" branch -q -d "$name" || die "removed the worktree, and left the branch $name"
echo "removed $name"
