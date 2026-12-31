#!/bin/bash
# Runs SwiftPM with every cache inside the repo, so nothing lands in ~/Library.
# `test` gets its own scratch folder so it can run at the same time as an app build.
# SCRATCH=<name> picks another one (use it when several people or agents build at once).
set -euo pipefail
cd "$(dirname "$0")/.."
sub="$1"; shift
extra=()
if [ "$sub" = test ]; then
  scratch=".build/${SCRATCH:-test}"
  # Command Line Tools alone do not put the Swift Testing macro plugin on the search path.
  plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
  [ -d "$plugins" ] && extra=(-Xswiftc -plugin-path -Xswiftc "$plugins")
else
  scratch=".build/${SCRATCH:-app}"
fi
export CLANG_MODULE_CACHE_PATH="$PWD/$scratch/module-cache"
exec swift "$sub" --scratch-path "$scratch" --cache-path "$scratch/cache" \
  --config-path "$scratch/config" --security-path "$scratch/security" ${extra[@]+"${extra[@]}"} "$@"
