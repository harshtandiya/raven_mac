#!/bin/bash
# One command, one answer: builds, then runs the self-test's parts and the RavenKit tests side by side.
# The release gate runs with the builds. --live adds the checks against the local test server.
# One line per suite, details only for failures. Full logs in .local/logs. Exit code 0 only if all passed.
# Usage: scripts/check.sh [--live]
set -uo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  "") live= ;;
  --live) live=1 ;;
  *) echo "usage: scripts/check.sh [--live]" >&2; exit 2 ;;
esac

logs=.local/logs
mkdir -p "$logs"
rm -f "$logs"/*.log "$logs"/*.status
export RAVEN_LIMIT="${RAVEN_LIMIT:-150}" # each self-test part stops itself after this many seconds
failed=0
total=$SECONDS

# run <name> <time limit in seconds> <command...>
run() {
  local name=$1 seconds=$2 started=$SECONDS
  shift 2
  perl -e 'alarm shift; exec @ARGV' "$seconds" "$@" >"$logs/$name.log" 2>&1
  echo "$? $((SECONDS - started))" >"$logs/$name.status"
}

# One line for a suite, and what went wrong if it did.
report() {
  local name=$1 code seconds note=""
  read -r code seconds <"$logs/$name.status"
  case $name in
    checks | screens | transcript | live) note="$(grep -c '^ok' "$logs/$name.log") ok, " ;;
    kit*) note="$(grep -oE 'with [0-9]+ tests' "$logs/$name.log" | tail -1 | cut -d' ' -f2) tests, " ;;
  esac
  if [ "$code" = 0 ]; then
    printf 'ok    %-11s %s%s s\n' "$name" "$note" "$seconds"
  else
    failed=1
    printf 'FAIL  %-11s %sexit %s, %s s   %s\n' "$name" "$note" "$code" "$seconds" "$logs/$name.log"
    local why
    why="$(grep -E '^FAIL|^TIMEOUT|checks FAILED|error:|✘|^release gate:' "$logs/$name.log" | head -20)"
    # Without the compiler's colors.
    sed $'s/\x1b\\[[0-9;]*m//g; s/^/      /' <<<"${why:-$(tail -15 "$logs/$name.log")}"
    [ "$code" = 142 ] && echo "      stopped: over its time limit"
  fi
  # A check that did not run is not a check that passed.
  grep '^skip' "$logs/$name.log" | sed 's/^/      /'
}

run build 600 env SCRATCH=check scripts/swift.sh build --product RavenMac &
run build-kit 600 env SCRATCH=check-test scripts/swift.sh test --filter nothing-just-build &
run gate 600 env SCRATCH=check-release scripts/build-app.sh --check &
wait
for name in build build-kit gate; do report "$name"; done
[ "$failed" = 0 ] || exit 1

app=.build/check/debug/RavenMac
server="$PWD/.local/testserver.json"
if [ -n "$live" ]; then
  if [ ! -f "$server" ] || ! run server 70 .local/server.sh start || ! grep -q '^0 ' "$logs/server.status"; then
    echo "FAIL  live        no local test server (.local/testserver.json, .local/server.sh), see $logs/server.log"
    exit 1
  fi
fi

parts="checks screens transcript kit"
run checks 200 env RAVEN_SELFTEST=1 "$app" &
run screens 200 env RAVEN_SELFTEST=screens "$app" &
run transcript 200 env RAVEN_SELFTEST=transcript "$app" &
run kit 300 env SCRATCH=check-test scripts/swift.sh test --skip ClientLiveTests &
if [ -n "$live" ]; then
  parts="$parts live"
  run live 200 env RAVEN_SELFTEST=live RAVEN_TEST_SERVER="$server" "$app" &
fi
wait
# After the others: it uses the same two users as the app's live checks, and they would see each other.
if [ -n "$live" ]; then
  parts="$parts kit-live"
  run kit-live 300 env SCRATCH=check-test scripts/swift.sh test --filter ClientLiveTests
fi
for name in $parts; do report "$name"; done

echo "$([ "$failed" = 0 ] && echo "all passed" || echo "FAILED") in $((SECONDS - total)) s"
exit "$failed"
